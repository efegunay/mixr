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

    init() {
        monitor.start()
    }
}
