import CoreAudio
import XCTest
@testable import Mixr

/// The row says when a saved setting is not applied (permission unknown, app not changed yet).
@MainActor
final class SavedSettingPendingTests: XCTestCase {
    private let suite = "MixrTests.SavedSettingPending"

    func testSavedSettingIsReportedAsPendingWhilePermissionIsUnknown() {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        SettingsStore(defaults: defaults).save(["com.example.Player": AppVolume(volume: 0.2)])
        let controller = VolumeController(store: SettingsStore(defaults: defaults))
        controller.setTapsAllowed(true, restoreSaved: false)
        let saved = AudioApp(
            id: "com.example.Player", pid: 999_999, bundleID: "com.example.Player", name: "Player",
            bundleURL: nil, processObjectIDs: [AudioObjectID(999_999)]
        )
        let untouched = AudioApp(
            id: "com.example.Other", pid: 999_998, bundleID: "com.example.Other", name: "Other",
            bundleURL: nil, processObjectIDs: [AudioObjectID(999_998)]
        )

        controller.appsChanged([saved, untouched])

        XCTAssertTrue(controller.isSavedSettingPending(for: saved))
        XCTAssertFalse(controller.isSavedSettingPending(for: untouched), "no saved setting, nothing pending")
    }
}
