import XCTest
@testable import Mixr

final class AppRowTextTests: XCTestCase {
    func testPercentRoundsAndClamps() {
        XCTAssertEqual(AppRowText.percent(0), "0%")
        XCTAssertEqual(AppRowText.percent(0.755), "76%")
        XCTAssertEqual(AppRowText.percent(1), "100%")
        XCTAssertEqual(AppRowText.percent(1.5), "100%")
        XCTAssertEqual(AppRowText.percent(-0.2), "0%")
        XCTAssertEqual(AppRowText.percent(.nan), "100%")
    }

    func testVolumeSymbol() {
        XCTAssertEqual(AppRowText.volumeSymbol(volume: 0.5, isMuted: true), "speaker.slash.fill")
        XCTAssertEqual(AppRowText.volumeSymbol(volume: 0, isMuted: false), "speaker.fill")
        XCTAssertEqual(AppRowText.volumeSymbol(volume: 0.3, isMuted: false), "speaker.wave.3.fill")
    }

    func testDisconnected() {
        XCTAssertFalse(AppRowText.isDisconnected(selectedUID: nil, connectedUIDs: []))
        XCTAssertFalse(AppRowText.isDisconnected(selectedUID: "a", connectedUIDs: ["a", "b"]))
        XCTAssertTrue(AppRowText.isDisconnected(selectedUID: "c", connectedUIDs: ["a", "b"]))
    }

    func testOutputTitle() {
        let devices = [OutputDevice(uid: "a", name: "MacBook Pro Speakers")]
        XCTAssertEqual(AppRowText.outputTitle(selectedUID: nil, devices: devices, savedName: nil), "System Output")
        XCTAssertEqual(AppRowText.outputTitle(selectedUID: "a", devices: devices, savedName: "Old"), "MacBook Pro Speakers")
        XCTAssertEqual(AppRowText.outputTitle(selectedUID: "x", devices: devices, savedName: "AirPods"), "AirPods")
        XCTAssertEqual(AppRowText.outputTitle(selectedUID: "x", devices: devices, savedName: nil), "Device")
    }
}

final class BluetoothSettingsTitleTests: XCTestCase {
    func testTitle() {
        XCTAssertEqual(BluetoothSettings.buttonTitle(deviceName: "Efe's AirPods Pro"), "AirPods Settings…")
        XCTAssertEqual(BluetoothSettings.buttonTitle(deviceName: "Efe’s airpods max"), "AirPods Settings…")
        XCTAssertEqual(BluetoothSettings.buttonTitle(deviceName: "Beats Studio"), "Bluetooth Settings…")
        XCTAssertEqual(BluetoothSettings.buttonTitle(deviceName: nil), "Bluetooth Settings…")
    }
}
