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

    init() {
        let volumes = self.volumes
        // Gate taps on the permission before the first app list arrives.
        volumes.setTapsAllowed(permission.state.allowsTaps, restoreSaved: permission.state.restoresSavedSettings)
        permission.onStateChange = { state in
            volumes.setTapsAllowed(state.allowsTaps, restoreSaved: state.restoresSavedSettings)
        }
        monitor.onAppsChanged = { apps in volumes.appsChanged(apps) }
        monitor.start()
        outputs.onChange = { volumes.reconcile() }
        outputs.start()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated {
                volumes.pruneQuitApps()
                volumes.reconcile()
                volumes.logShortBuffers()
            }
        }
        // Devices and aggregates can come back reset after sleep: rebuild taps shortly after wake.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { volumes.rebuildAll() }
            }
        }
        // Release taps and aggregate devices before the process exits.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { volumes.stopAll() }
        }
    }
}
