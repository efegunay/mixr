import Foundation
import Observation
import os

/// Connects the control API to Mixr's controllers. Every change goes through the same methods
/// the menu uses (`VolumeController`, `OutputVolumeController`), so the API adds no second
/// audio path and the menu always shows what a client set.
///
/// Events: watches the app list, per-app settings, the output volume, the device list and the
/// microphone mute with Observation and sends `apps.changed`, `output.changed`,
/// `devices.changed` or `input.changed` to subscribed
/// clients when what they would read changed (coalesced to one send per main-queue turn).
@MainActor
final class ControlService: ControlTarget {
    private let permission: AudioCapturePermission
    private let monitor: AudioAppMonitor
    private let volumes: VolumeController
    private let outputs: OutputDeviceMonitor
    private let outputVolume: OutputVolumeController
    private let input: InputMuteController
    private var server: ControlServer?
    private var lastSent: [ControlTopic: Data] = [:]
    private var publishScheduled = false
    private let spectrum = SpectrumController()
    private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "ControlService")

    init(permission: AudioCapturePermission, monitor: AudioAppMonitor, volumes: VolumeController,
         outputs: OutputDeviceMonitor, outputVolume: OutputVolumeController, input: InputMuteController) {
        self.permission = permission
        self.monitor = monitor
        self.volumes = volumes
        self.outputs = outputs
        self.outputVolume = outputVolume
        self.input = input
    }

    func start(socketURL: URL = ControlAPI.defaultSocketURL) {
        let server = ControlServer(socketURL: socketURL) { [unowned self] in ControlSession(target: self) }
        do {
            try server.start()
            self.server = server
            spectrum.send = { [weak server] line, session in server?.send(line, toSession: session) }
            observe()
        } catch {
            // Mixr works as before without the API (e.g. a second copy is already running).
            logger.error("Control API not started: \(String(describing: error), privacy: .public)")
        }
    }

    func stop() {
        spectrum.stopAll()
        server?.stop()
        server = nil
    }

    // MARK: ControlTarget (reads)

    var controlApps: [ControlApp] {
        monitor.apps.map(controlApp)
    }

    var controlOutput: ControlOutput {
        ControlOutput(name: outputVolume.deviceName, volume: outputVolume.volume, muted: outputVolume.isMuted,
                      canSetVolume: outputVolume.canSetVolume, canMute: outputVolume.canMute)
    }

    var controlDevices: [ControlDevice] {
        outputs.devices.map { ControlDevice(uid: $0.uid, name: $0.name) }
    }

    private func controlApp(_ app: AudioApp) -> ControlApp {
        let setting = volumes.setting(for: app)
        return ControlApp(appID: app.id, name: app.name, bundleID: app.bundleID, volume: setting.volume,
                          muted: setting.isMuted, outputUID: setting.outputUID)
    }

    // MARK: ControlTarget (changes)

    /// Apps can only be changed while they play and Mixr may tap (same rule as the menu, which
    /// lists only playing apps and shows the permission card otherwise).
    private func playingApp(_ appID: String) -> Result<AudioApp, ControlErrorCode> {
        guard permission.state.allowsTaps else { return .failure(.permissionDenied) }
        guard let app = monitor.apps.first(where: { $0.id == appID }) else { return .failure(.appNotRunning) }
        return .success(app)
    }

    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode> {
        playingApp(appID).map { app in
            // `setVolume` clamps with `AppVolume.clampedVolume`.
            volumes.setVolume(volume, for: app)
            return controlApp(app)
        }
    }

    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode> {
        playingApp(appID).map { app in
            // Absolute, so sending it twice gives the same result.
            if volumes.setting(for: app).isMuted != muted { volumes.toggleMute(for: app) }
            return controlApp(app)
        }
    }

    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode> {
        playingApp(appID).flatMap { app in
            var name: String?
            if let uid {
                guard let device = outputs.devices.first(where: { $0.uid == uid }) else {
                    return .failure(.deviceNotFound)
                }
                name = device.name
            }
            volumes.setOutput(uid, name: name, for: app)
            return .success(controlApp(app))
        }
    }

    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode> {
        outputVolume.refresh()
        guard outputVolume.canSetVolume else { return .failure(.notSupported) }
        outputVolume.setVolume(AppVolume.clampedVolume(volume))
        return .success(controlOutput)
    }

    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode> {
        outputVolume.refresh()
        guard outputVolume.canMute else { return .failure(.notSupported) }
        if outputVolume.isMuted != muted { outputVolume.toggleMute() }
        return .success(controlOutput)
    }

    // MARK: Microphone (deckOS protocol.md 9.2 `input.*`)

    var controlInput: ControlInput {
        ControlInput(name: input.deviceName, muted: input.isMuted, canMute: input.canMute, held: input.isHeld)
    }

    /// Absolute mute, or a push-to-talk lease (`holdSeconds`, only with `muted == false`) that
    /// `InputMuteController` ends by itself.
    func setInputMuted(_ muted: Bool, holdSeconds: Double?, session: Int) -> Result<ControlInput, ControlErrorCode> {
        setInputMuted(muted, holdSeconds: holdSeconds, holdID: nil, session: session)
    }

    /// `holdID` names the press a lease belongs to (deckOS protocol.md 9.2, review B2).
    func setInputMuted(_ muted: Bool, holdSeconds: Double?, holdID: Int?,
                       session: Int) -> Result<ControlInput, ControlErrorCode> {
        input.refresh()
        guard input.canMute else { return .failure(.notSupported) }
        let ok: Bool
        if let holdSeconds, !muted {
            ok = input.hold(owner: session, holdID: holdID, lease: holdSeconds)
        } else {
            ok = input.setMuted(muted, sender: session)
        }
        return ok ? .success(controlInput) : .failure(.notSupported)
    }

    func sessionClosed(_ session: Int) {
        input.closed(owner: session)
        spectrum.stop(session: session)
    }

    // MARK: Spectrum (deckOS protocol.md 9.2 `spectrum.*`, security.md 8)

    /// Only a playing app, and only with the audio capture permission, like every other tap.
    func startSpectrum(appID: String, leaseSeconds: Double, session: Int) -> Result<ControlSpectrum, ControlErrorCode> {
        playingApp(appID).flatMap { spectrum.start(app: $0, leaseSeconds: leaseSeconds, session: session) }
    }

    func stopSpectrum(session: Int) {
        spectrum.stop(session: session)
    }

    // MARK: Events

    /// Re-arms after every change: Observation reports only the first change after tracking.
    private func observe() {
        withObservationTracking {
            for topic in ControlTopic.allCases { _ = snapshot(topic) }
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.server != nil else { return }
                    self.schedulePublish()
                    self.observe()
                }
            }
        }
    }

    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.publishScheduled = false
                self.publish()
            }
        }
    }

    /// Sends a topic only when its content changed, so the 5 s refresh timers do not wake clients.
    private func publish() {
        guard let server else { return }
        for topic in ControlTopic.allCases {
            let current = snapshot(topic)
            guard lastSent[topic] != current else { continue }
            lastSent[topic] = current
            server.broadcast(topic, target: self)
        }
    }

    private func snapshot(_ topic: ControlTopic) -> Data {
        ControlSession.eventLine(topic, target: self)
    }
}
