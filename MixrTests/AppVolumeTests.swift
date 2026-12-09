import XCTest
@testable import Mixr

final class AppVolumeTests: XCTestCase {
    func testDefaultNeedsNoTap() {
        XCTAssertTrue(AppVolume().isDefault)
        XCTAssertFalse(AppVolume(volume: 0.5, isMuted: false).isDefault)
        XCTAssertFalse(AppVolume(volume: 1, isMuted: true).isDefault)
    }

    func testMuteOverridesVolume() {
        XCTAssertEqual(AppVolume(volume: 0.8, isMuted: true).effectiveGain, 0)
        XCTAssertEqual(AppVolume(volume: 0.8, isMuted: false).effectiveGain, 0.8)
    }
}
