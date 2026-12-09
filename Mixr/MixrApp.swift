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
        monitor.onAppsChanged = { apps in volumes.appsChanged(apps) }
        monitor.start()
        outputs.start()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { volumes.logShortBuffers() }
        }
        // Release taps and aggregate devices before the process exits.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { volumes.stopAll() }
        }
    }
}
