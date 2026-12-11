import Sparkle
import SwiftUI

@main
struct MixrApp: App {
    @State private var model = AppModel()
    @State private var updater = AppUpdater()

    var body: some Scene {
        MenuBarExtra("Mixr", systemImage: "slider.vertical.3") {
            MenuContentView(model: model,
                            checkForUpdates: updater.isAvailable ? { updater.checkForUpdates() } : nil)
        }
        .menuBarExtraStyle(.window)
    }
}

/// In-app updates with Sparkle (scripts/release.sh, README "Updates").
///
/// The feed (`SUFeedURL`, HTTPS, signed) lists one notarized .dmg on this repo's latest release.
/// Sparkle installs an update only if its EdDSA signature matches this copy's `SUPublicEDKey`, and
/// asks first. Only a Release copy in an Applications folder that was built with the key (by
/// scripts/release.sh) updates itself; a copy from scripts/install.sh or Xcode never does.
/// Kept in this file because MixrTests compiles every other app source without Sparkle.
final class AppUpdater: NSObject, SPUStandardUserDriverDelegate {
    private var controller: SPUStandardUpdaterController?
    private(set) var isAvailable = false

    override init() {
        super.init()
        #if !DEBUG
        let info = Bundle.main.infoDictionary
        let key = info?["SUPublicEDKey"] as? String ?? ""
        let feed = info?["SUFeedURL"] as? String ?? ""
        let parent = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        guard !key.isEmpty, feed.hasPrefix("https://"), parent == "/Applications" || parent == userApps
        else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil,
                                                  userDriverDelegate: self)
        isAvailable = true
        #endif
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    // A menu bar app: a daily check never steals focus; only a check from the menu comes forward.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if handleShowingUpdate && state.userInitiated { NSApp.activate(ignoringOtherApps: true) }
    }
}
