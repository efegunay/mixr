import XCTest
@testable import Mixr

/// Saved settings are checked when loaded (Codex review 3.6).
final class SavedSettingsValidationTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "MixrTests.SavedSettingsValidation"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func saveRaw(_ json: String) {
        defaults.set(Data(json.utf8), forKey: SettingsStore.key)
    }

    func testOutOfRangeVolumesAreClampedOnLoad() {
        saveRaw("""
        {"com.a": {"volume": -3, "isMuted": false},
         "com.b": {"volume": 1e30, "isMuted": false},
         "com.c": {"volume": 0.4, "isMuted": true}}
        """)
        let settings = SettingsStore(defaults: defaults).load()
        XCTAssertEqual(settings["com.a"]?.volume, 0)
        XCTAssertEqual(settings["com.b"]?.volume, 1)
        XCTAssertEqual(settings["com.c"], AppVolume(volume: 0.4, isMuted: true))
    }

    func testOneBadEntryDoesNotDropTheOthers() {
        saveRaw("""
        {"com.bad": {"volume": "loud"},
         "com.list": [1, 2],
         "com.good": {"volume": 0.5, "isMuted": false, "outputUID": "Speakers"}}
        """)
        let settings = SettingsStore(defaults: defaults).load()
        XCTAssertEqual(Array(settings.keys), ["com.good"])
        XCTAssertEqual(settings["com.good"]?.outputUID, "Speakers")
    }

    func testLoadedVolumeIsSafeForThePercentLabel() {
        saveRaw(#"{"com.a": {"volume": 3.4e38, "isMuted": false}}"#)
        let volume = SettingsStore(defaults: defaults).load()["com.a"]?.volume ?? -1
        XCTAssertEqual(Int((volume * 100).rounded()), 100)
    }
}
