import CoreAudio
import XCTest
@testable import Mixr

@MainActor
final class PermissionGateTests: XCTestCase {
    private let suite = "MixrTests.PermissionGate"

    func testOnlyGrantedOrUnreadablePermissionAllowsTaps() {
        XCTAssertTrue(AudioCapturePermissionState.granted.allowsTaps)
        XCTAssertTrue(AudioCapturePermissionState.unknown.allowsTaps)
        XCTAssertFalse(AudioCapturePermissionState.denied.allowsTaps)
        XCTAssertFalse(AudioCapturePermissionState.notDetermined.allowsTaps)
    }

    /// With taps not allowed, saved or new settings must not try to tap the app (which would
    /// mute it with no audio coming back); the setting itself is still kept.
    func testNoTapIsAttemptedWhileNotAllowed() {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = VolumeController(store: SettingsStore(defaults: defaults))
        controller.setTapsAllowed(false)
        let app = AudioApp(
            id: "com.example.Player", pid: 999_999, bundleID: "com.example.Player", name: "Player",
            bundleURL: nil, processObjectIDs: [AudioObjectID(999_999)]
        )

        controller.appsChanged([app])
        controller.setVolume(0.4, for: app)
        controller.reconcile()

        XCTAssertNil(controller.errors[app.id], "a tap was attempted")
        XCTAssertEqual(controller.setting(for: app).volume, 0.4, accuracy: 1e-6)
    }
}
