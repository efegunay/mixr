import XCTest
@testable import Mixr

final class OutputRoutingTests: XCTestCase {
    func testChosenDeviceNeedsATap() {
        XCTAssertFalse(AppVolume(outputUID: "BuiltInSpeakerDevice").isDefault)
        XCTAssertTrue(AppVolume(outputUID: nil).isDefault)
    }

    func testDriftCompensationOnForWiredOutput() {
        XCTAssertTrue(ProcessTap.needsTapDriftCompensation(tapRate: 48_000, outputRate: 48_000, outputIsBluetooth: false))
    }

    func testDriftCompensationOffForBluetoothAtSameRate() {
        XCTAssertFalse(ProcessTap.needsTapDriftCompensation(tapRate: 48_000, outputRate: 48_000, outputIsBluetooth: true))
    }

    func testDriftCompensationOnForBluetoothAtDifferentRate() {
        XCTAssertTrue(ProcessTap.needsTapDriftCompensation(tapRate: 48_000, outputRate: 44_100, outputIsBluetooth: true))
    }

    func testUnknownRateCountsAsEqual() {
        XCTAssertFalse(ProcessTap.needsTapDriftCompensation(tapRate: 0, outputRate: 44_100, outputIsBluetooth: true))
    }
}
