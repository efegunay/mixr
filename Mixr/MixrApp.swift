import SwiftUI

@main
struct MixrApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Mixr", systemImage: "slider.vertical.3") {
            MenuContentView(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the long-lived services. Created once at launch, so the app list is live
/// even before the menu is opened.
@MainActor
@Observable
final class AppModel {
    let permission = AudioCapturePermission()
    let monitor = AudioAppMonitor()
    let volumes = VolumeController()
    let outputs = OutputDeviceMonitor()
    let outputVolume = OutputVolumeController()
    /// Default microphone mute for deckOS push-to-talk; changed only through the control API.
    let inputMute = InputMuteController()
    /// Local API for deckOS (Unix socket, same user only); see `ControlServer`.
    @ObservationIgnored private var control: ControlService?

    init() {
        let volumes = self.volumes
        // Gate taps on the permission before the first app list arrives.
        volumes.setTapsAllowed(permission.state.allowsTaps, restoreSaved: permission.state.restoresSavedSettings)
        permission.onStateChange = { state in
            volumes.setTapsAllowed(state.allowsTaps, restoreSaved: state.restoresSavedSettings)
        }
        monitor.onAppsChanged = { apps in volumes.appsChanged(apps) }
        monitor.start()
        let outputVolume = self.outputVolume
        outputs.onChange = {
            volumes.reconcile()
            outputVolume.refresh()
        }
        outputs.start()
        outputVolume.refresh()
        let inputMute = self.inputMute
        inputMute.refresh()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                volumes.pruneQuitApps()
                volumes.reconcile()
                volumes.logShortBuffers()
                outputVolume.refresh()
                inputMute.refresh()
            }
        }
        // Devices and aggregates can come back reset after sleep: rebuild taps shortly after wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            // A push-to-talk hold does not survive sleep (its lease clock stood still).
            MainActor.assumeIsolated { inputMute.didWake() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { volumes.rebuildAll() }
            }
        }
        // Unit tests run inside the app; they start their own servers on temporary sockets.
        let control = ControlService(permission: permission, monitor: monitor, volumes: volumes,
                                     outputs: outputs, outputVolume: outputVolume, input: inputMute)
        self.control = control
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            control.start()
        }
        // Release taps and aggregate devices before the process exits.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                control.stop()
                volumes.stopAll()
            }
        }
    }
}
