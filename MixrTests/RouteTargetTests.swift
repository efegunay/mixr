import XCTest
@testable import Mixr

final class RouteTargetTests: XCTestCase {
    private func target(_ chosen: String?, connected: Set<String>, defaultUID: String?) -> String? {
        VolumeController.routeTarget(chosen: chosen, isConnected: { connected.contains($0) }, defaultUID: defaultUID)
    }

    func testConnectedChosenDeviceWins() {
        XCTAssertEqual(target("headphones", connected: ["headphones", "speakers"], defaultUID: "speakers"), "headphones")
    }

    func testDisconnectedChosenDeviceFallsBackToDefault() {
        XCTAssertEqual(target("airpods", connected: ["speakers"], defaultUID: "speakers"), "speakers")
    }

    func testSystemOutputFollowsDefault() {
        XCTAssertEqual(target(nil, connected: ["speakers", "monitor"], defaultUID: "monitor"), "monitor")
    }
}
