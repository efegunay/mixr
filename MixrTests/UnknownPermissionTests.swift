import CoreAudio
import XCTest
@testable import Mixr

/// While the permission cannot be read, saved settings are not applied on their own
/// (Codex review 3.5); the user can still change apps by hand.
@MainActor
final class UnknownPermissionTests: XCTestCase {
    private let suite = "MixrTests.UnknownPermission"

    func testOnlyAConfirmedGrantRestoresSavedSettings() {
        XCTAssertTrue(AudioCapturePermissionState.granted.restoresSavedSettings)
        XCTAssertFalse(AudioCapturePermissionState.unknown.restoresSavedSettings)
        XCTAssertFalse(AudioCapturePermissionState.denied.restoresSavedSettings)
        XCTAssertFalse(AudioCapturePermissionState.notDetermined.restoresSavedSettings)
    }

    func testAutomaticTapPolicy() {
        let changed = AppVolume(volume: 0.5)
        XCTAssertTrue(VolumeController.shouldTapOnItsOwn(setting: changed, restoreSaved: true, changedThisRun: false))
        XCTAssertFalse(VolumeController.shouldTapOnItsOwn(setting: changed, restoreSaved: false, changedThisRun: false))
        XCTAssertTrue(VolumeController.shouldTapOnItsOwn(setting: changed, restoreSaved: false, changedThisRun: true))
        XCTAssertFalse(VolumeController.shouldTapOnItsOwn(setting: AppVolume(), restoreSaved: true, changedThisRun: true))
    }

    /// Permission unreadable: a saved setting must not tap the app when it starts playing or on
    /// reconcile (no tap attempt means no error recorded), and the setting is kept.
    func testSavedSettingIsNotAppliedWhilePermissionIsUnknown() {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        SettingsStore(defaults: defaults).save(["com.example.Player": AppVolume(volume: 0.2)])
        let controller = VolumeController(store: SettingsStore(defaults: defaults))
        controller.setTapsAllowed(true, restoreSaved: false)
        let app = AudioApp(
            id: "com.example.Player", pid: 999_999, bundleID: "com.example.Player", name: "Player",
            bundleURL: nil, processObjectIDs: [AudioObjectID(999_999)]
        )

        controller.appsChanged([app])
        controller.reconcile()

        XCTAssertNil(controller.errors[app.id], "a tap was attempted")
        XCTAssertEqual(controller.setting(for: app).volume, 0.2, accuracy: 1e-6)
        XCTAssertTrue(controller.tapsAllowed)
        XCTAssertFalse(controller.restoresSavedSettings)
    }
}
