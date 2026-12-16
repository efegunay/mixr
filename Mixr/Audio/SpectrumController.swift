import CoreAudio
import Foundation
import os

/// Runs analysis taps for the apps a control client watches (deckOS protocol.md 9.2
/// `spectrum.*`, security.md 8). A tap exists only while a lease on its app is live: with no
/// lease there is no tap, no timer and no cost. Main thread.
@MainActor
final class SpectrumController {
    /// Sends one `spectrum.frame` line to a connection.
    var send: @MainActor (Data, Int) -> Void = { _, _ in }

    private var leases = SpectrumLeases()
    private struct Running {
        let tap: ProcessTap
        let ring: SpectrumRing
    }
    private var running: [String: Running] = [:]
    private var timer: DispatchSourceTimer?
    private lazy var analyzer = SpectrumAnalyzer()
    private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "Spectrum")

    /// Starts or renews a lease; starts the app's tap when it is the first. The caller checked
    /// that taps are allowed.
    func start(app: AudioApp, leaseSeconds: Double, session: Int) -> Result<ControlSpectrum, ControlErrorCode> {
        // A new helper process or a relaunch under the same ID: rebuild the tap so it hears it
        // (same rule as VolumeController.appsChanged).
        if let run = running[app.id], !Set(app.processObjectIDs).isSubset(of: run.tap.processObjectIDs) {
            run.tap.stop()
            running[app.id] = nil
        }
        if running[app.id] == nil {
            let ring = SpectrumRing()
            let tap = ProcessTap(processObjectIDs: app.processObjectIDs, outputUID: nil, gain: 1, spectrum: ring)
            do {
                try tap.start(name: app.name)
            } catch {
                logger.error("Spectrum tap failed: \(String(describing: error), privacy: .public)")
                return .failure(.notSupported)
            }
            running[app.id] = Running(tap: tap, ring: ring)
            logger.notice("Spectrum on for \(app.name, privacy: .private)")
        }
        // A floor keeps a start/stop loop from rebuilding the tap many times a second.
        leases.start(session: session, appID: app.id, seconds: max(leaseSeconds, 0.5), now: Date())
        tidy()
        startTimer()
        return .success(ControlSpectrum(appID: app.id, bands: SpectrumBands.count, lowHz: SpectrumBands.lowHz,
                                        highHz: SpectrumBands.highHz, floorDB: SpectrumBands.floorDB,
                                        fps: SpectrumBands.fps))
    }

    func stop(session: Int) {
        leases.stop(session: session)
        tidy()
    }

    /// Everything off (Mixr quitting). A lost permission ends taps at the next failed renewal (<= 10 s).
    func stopAll() {
        leases = SpectrumLeases()
        tidy()
    }

    /// Stops taps nobody watches, and the timer when none is left.
    private func tidy() {
        let watched = leases.appIDs
        for (appID, run) in running where !watched.contains(appID) {
            run.tap.stop()
            running[appID] = nil
            logger.notice("Spectrum off")
        }
        if running.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = 1.0 / Double(SpectrumBands.fps)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        leases.expire(now: Date())
        tidy()
        guard let analyzer = analyzer else { return }
        for (appID, run) in running {
            // The ring holds what the IO block saw, at the aggregate's (output's) rate.
            let rate = run.tap.ioSampleRate > 0 ? run.tap.ioSampleRate : 48000
            guard let levels = analyzer.levels(from: run.ring, sampleRate: rate) else { continue }
            let line = ControlReply.line(type: "spectrum.frame", re: nil,
                                         body: ControlReply.SpectrumFrameBody(appID: appID, levels: levels))
            for session in leases.sessions(watching: appID) { send(line, session) }
        }
    }
}
