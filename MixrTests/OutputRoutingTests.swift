import XCTest
@testable import Mixr

final class OutputRoutingTests: XCTestCase {
    func testChosenDeviceNeedsATap() {
        XCTAssertFalse(AppVolume(outputUID: "BuiltInSpeakerDevice").isDefault)
        XCTAssertTrue(AppVolume(outputUID: nil).isDefault)
    }

    private func drift(tap: Double, out: Double, bluetooth: Bool, isDefault: Bool) -> Bool {
        ProcessTap.needsTapDriftCompensation(tapRate: tap, outputRate: out, outputIsBluetooth: bluetooth, outputIsDefault: isDefault)
    }

    func testDriftCompensationOnForWiredOutput() {
        XCTAssertTrue(drift(tap: 48_000, out: 48_000, bluetooth: false, isDefault: true))
    }

    func testDriftCompensationOffForDefaultBluetoothAtSameRate() {
        XCTAssertFalse(drift(tap: 48_000, out: 48_000, bluetooth: true, isDefault: true))
    }

    func testDriftCompensationOnForNonDefaultBluetooth() {
        // The tap follows the default device's clock, not the Bluetooth device's.
        XCTAssertTrue(drift(tap: 48_000, out: 48_000, bluetooth: true, isDefault: false))
    }

    func testDriftCompensationOnForBluetoothAtDifferentRate() {
        XCTAssertTrue(drift(tap: 48_000, out: 44_100, bluetooth: true, isDefault: true))
    }

    func testUnknownRateCountsAsEqual() {
        XCTAssertFalse(drift(tap: 0, out: 44_100, bluetooth: true, isDefault: true))
    }
}
