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
