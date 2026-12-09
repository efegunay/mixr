import XCTest
@testable import Mixr

final class SettingsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "MixrTests.SettingsStore"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testRoundTripByBundleID() {
        let store = SettingsStore(defaults: defaults)
        let music = AppVolume(volume: 0.3, isMuted: true, outputUID: "BuiltInSpeakerDevice", outputName: "MacBook Pro Speakers")
        store.save(["com.apple.Music": music])
        XCTAssertEqual(SettingsStore(defaults: defaults).load(), ["com.apple.Music": music])
    }

    func testAppsWithoutBundleIDAndDefaultsAreNotSaved() {
        let store = SettingsStore(defaults: defaults)
        store.save([
            "pid:123": AppVolume(volume: 0.5),
            "com.apple.Safari": AppVolume(),
            "com.google.Chrome": AppVolume(volume: 0.8),
        ])
        XCTAssertEqual(Array(store.load().keys), ["com.google.Chrome"])
    }

    func testMissingOrCorruptDataLoadsEmpty() {
        XCTAssertEqual(SettingsStore(defaults: defaults).load(), [:])
        defaults.set(Data("not json".utf8), forKey: SettingsStore.key)
        XCTAssertEqual(SettingsStore(defaults: defaults).load(), [:])
    }
}
