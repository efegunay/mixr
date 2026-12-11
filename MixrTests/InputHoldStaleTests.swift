import XCTest
@testable import Mixr

/// A push-to-talk hold that ended (absolute mute, wake, input device change) is not reopened by a
/// late renewal of the same press, and its 60 s cap does not start over (deckOS review B2,
/// protocol.md 9.2 `holdID`, security.md 8).
@MainActor
final class InputHoldStaleTests: XCTestCase {
    // MARK: With holdID

    func testMuteFromTheOwnerEndsThePress() {
        var h = InputHold()
        XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: 0), .unmute)
        h.release(by: 1)                                      // the "mute all" key, same connection
        XCTAssertFalse(h.isActive)
        XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: 1), .none, "a late renewal stays muted")
        XCTAssertFalse(h.isActive)
        XCTAssertEqual(h.hold(owner: 1, holdID: 2, lease: 3, now: 2), .unmute, "a new press opens it")
        XCTAssertEqual(h.startedAt, 2)
    }

    func testWakeAndInputChangeRefuseOldRenewals() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 5, lease: 3, now: 0)
        h.revoke()                                            // wake or input device change
        XCTAssertEqual(h.hold(owner: 1, holdID: 5, lease: 3, now: 1), .none)
        XCTAssertEqual(h.hold(owner: 1, holdID: 4, lease: 3, now: 1), .none, "an older press neither")
        XCTAssertNil(h.deadline)
        XCTAssertEqual(h.hold(owner: 1, holdID: 6, lease: 3, now: 2), .unmute)
    }

    func testCapIsNotResetForTheSamePress() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 1, lease: 3, now: 0)
        _ = h.hold(owner: 1, holdID: 1, lease: 3, now: 30)
        h.revoke()
        for t in stride(from: 31.0, through: 90, by: 1) {
            XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: t), .none)
        }
        XCTAssertFalse(h.isActive)
    }

    func testRenewalsOfOneStillStopAtTheCap() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 1, lease: 3, now: 0)
        var t = 1.0
        while t < 70 {
            _ = h.hold(owner: 1, holdID: 1, lease: 3, now: t)
            if h.tick(now: t) == .mute { break }
            t += 1
        }
        XCTAssertEqual(t, InputHold.maxHoldSeconds)
        XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: 61), .none)
    }

    func testLeaseRunsOutAndCloseMutes() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 1, lease: 3, now: 0)
        XCTAssertEqual(h.tick(now: 3), .mute)
        XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: 4), .none)
        _ = h.hold(owner: 1, holdID: 2, lease: 3, now: 5)
        XCTAssertEqual(h.closed(owner: 1), .mute)
        XCTAssertEqual(h.hold(owner: 1, holdID: 2, lease: 3, now: 6), .unmute,
                       "a closed connection's ids are gone; Mixr numbers each connection anew")
    }

    func testAnotherConnectionCannotRevivePressThatEnded() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 3, lease: 3, now: 0)
        h.release(by: 2)                                      // mute from another connection
        XCTAssertEqual(h.hold(owner: 1, holdID: 3, lease: 3, now: 1), .none)
        XCTAssertFalse(h.isActive)
    }

    func testTakeoverDoesNotLetTheLoserReopen() {
        var h = InputHold()
        _ = h.hold(owner: 1, holdID: 1, lease: 3, now: 0)
        XCTAssertEqual(h.hold(owner: 2, holdID: 1, lease: 3, now: 1), .unmute, "takeover keeps it open")
        h.release(by: 2)
        XCTAssertEqual(h.hold(owner: 1, holdID: 1, lease: 3, now: 2), .none)
        XCTAssertEqual(h.hold(owner: 2, holdID: 1, lease: 3, now: 2), .none)
        XCTAssertFalse(h.isActive)
    }

    // MARK: Without holdID (older clients)

    func testRevokeBlocksAnOlderClientUntilItsKeyUp() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        h.revoke()
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 1), .none, "wake: the held key does not reopen it")
        h.release(by: 1)                                      // its key up
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 2), .unmute, "the next press does")
    }

    func testMuteFromElsewhereBlocksAnOlderClient() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        h.release(by: nil)                                    // Mixr itself
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 1), .none)
        h.release(by: 2)
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 1), .none, "another connection's mute is no key up")
        XCTAssertEqual(h.closed(owner: 1), .none)
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 2), .unmute)
    }

    // MARK: Wire

    func testParsesHoldID() throws {
        let ok = #"{"type":"input.setMuted","id":1,"body":{"muted":false,"holdSeconds":3,"holdID":7}}"#
        XCTAssertEqual(try ControlRequest.parse(Data(ok.utf8)).result.get(),
                       .inputSetMuted(muted: false, holdSeconds: 3, holdID: 7))
        let bad = [
            #"{"type":"input.setMuted","id":2,"body":{"muted":true,"holdID":7}}"#,
            #"{"type":"input.setMuted","id":3,"body":{"muted":false,"holdID":7}}"#,
            #"{"type":"input.setMuted","id":4,"body":{"muted":false,"holdSeconds":3,"holdID":-1}}"#,
            #"{"type":"input.setMuted","id":5,"body":{"muted":false,"holdSeconds":3,"holdID":"a"}}"#,
        ]
        for json in bad {
            guard case .failure(let code) = ControlRequest.parse(Data(json.utf8)).result else {
                return XCTFail("accepted: \(json)")
            }
            XCTAssertEqual(code, .badMessage, json)
        }
    }

    func testSessionPassesHoldIDToTheTarget() throws {
        let target = PressTarget()
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(Data(#"{"type":"hello","id":0,"body":{"api":{"min":1,"max":1}}}"#.utf8))
        _ = session.handle(Data(#"{"type":"input.setMuted","id":1,"body":{"muted":false,"holdSeconds":3,"holdID":4}}"#.utf8))
        XCTAssertEqual(target.calls, ["hold \(session.id) 4"])
    }
}

@MainActor
private final class PressTarget: ControlTarget {
    var calls: [String] = []
    var controlApps: [ControlApp] { [] }
    var controlOutput: ControlOutput { ControlOutput(name: nil, volume: nil, muted: false, canSetVolume: false, canMute: false) }
    var controlDevices: [ControlDevice] { [] }
    var controlInput: ControlInput { ControlInput(name: "Mic", muted: false, canMute: true, held: true) }
    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func setInputMuted(_ muted: Bool, holdSeconds: Double?, session: Int) -> Result<ControlInput, ControlErrorCode> {
        calls.append("old \(session)")
        return .success(controlInput)
    }
    func setInputMuted(_ muted: Bool, holdSeconds: Double?, holdID: Int?,
                       session: Int) -> Result<ControlInput, ControlErrorCode> {
        calls.append("hold \(session) \(holdID.map(String.init) ?? "nil")")
        return .success(controlInput)
    }
}

/// Several connections without `holdID` (review B2, "no new implicit open path").
@MainActor
final class InputHoldStaleConnectionsTests: XCTestCase {
    func testRevokeBlocksEveryOlderHolder() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        _ = h.hold(owner: 2, lease: 3, now: 1)               // takes it over
        h.revoke()
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 2), .none)
        XCTAssertEqual(h.hold(owner: 2, lease: 3, now: 2), .none)
        XCTAssertFalse(h.isActive)
    }

    func testOlderHolderBlockedWhenANewerClientTookOver() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        _ = h.hold(owner: 2, holdID: 1, lease: 3, now: 1)
        h.revoke()
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 2), .none)
        XCTAssertEqual(h.hold(owner: 2, lease: 3, now: 2), .none, "leaving holdID out does not help")
    }

    func testKeyUpOfTheOwnerBlocksTheOtherHolders() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        _ = h.hold(owner: 2, lease: 3, now: 1)
        h.release(by: 2)
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 2), .none, "its renewal is no new press")
        XCTAssertEqual(h.hold(owner: 2, lease: 3, now: 3), .unmute, "the one that let go can press again")
        h.release(by: 1)                                      // 1's key up lifts its block
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 4), .unmute)
    }
}
