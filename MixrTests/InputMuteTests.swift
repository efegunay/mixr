import XCTest
@testable import Mixr

/// Push-to-talk and "microphones off" through the control API (deckOS docs/protocol.md 9.2
/// `input.*`, security.md 8): the lease logic and the wire format.
@MainActor
final class InputMuteTests: XCTestCase {
    // MARK: InputHold

    func testHoldUnmutesAndRunsOut() {
        var h = InputHold()
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 0), .unmute)
        XCTAssertTrue(h.isActive)
        XCTAssertEqual(h.deadline, 3)
        XCTAssertEqual(h.tick(now: 2.9), .none)
        XCTAssertEqual(h.tick(now: 3), .mute, "no renewal: muted again")
        XCTAssertFalse(h.isActive)
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 4), .none, "a late renewal does not reopen it")
        h.release()
        XCTAssertEqual(h.hold(owner: 1, lease: 3, now: 5), .unmute, "a new press after the release does")
    }

    func testRenewalsStopAtTheCap() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        var t = 1.0
        while t < 70 {
            _ = h.hold(owner: 1, lease: 3, now: t)
            if h.tick(now: t) == .mute { break }
            t += 1
        }
        XCTAssertEqual(t, InputHold.maxHoldSeconds, "muted after 60 s however often it is renewed")
        XCTAssertFalse(h.isActive)
    }

    func testLeaseIsClampedAndOwnerCloseMutes() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 100, now: 0)
        XCTAssertEqual(h.deadline, InputHold.maxLeaseSeconds)
        _ = h.hold(owner: 1, lease: 0.01, now: 0)
        XCTAssertEqual(h.deadline, InputHold.minLeaseSeconds)
        XCTAssertEqual(h.closed(owner: 2), .none, "another connection closing changes nothing")
        XCTAssertEqual(h.closed(owner: 1), .mute)
        XCTAssertNil(h.owner)
        XCTAssertEqual(h.closed(owner: 1), .none)
    }

    func testAnotherConnectionTakesTheHoldOver() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 3, now: 0)
        XCTAssertEqual(h.hold(owner: 2, lease: 3, now: 1), .unmute)
        XCTAssertEqual(h.closed(owner: 1), .none, "the first one no longer owns it")
        XCTAssertEqual(h.closed(owner: 2), .mute)
    }

    func testTakeoverKeepsCountingTowardsTheCap() {
        var h = InputHold()
        _ = h.hold(owner: 1, lease: 10, now: 0)
        _ = h.hold(owner: 2, lease: 10, now: 55)
        XCTAssertEqual(h.deadline, InputHold.maxHoldSeconds, "two clients taking turns still stop at 60 s")
    }

    // MARK: Wire

    private func line(_ json: String) -> Data { Data(json.utf8) }

    private func object(_ data: Data) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: data.dropLast())
        return try XCTUnwrap(value as? [String: Any])
    }

    func testParsesInputRequests() {
        let ok: [(String, ControlRequest)] = [
            (#"{"type":"input.get","id":1}"#, .inputGet),
            (#"{"type":"input.setMuted","id":2,"body":{"muted":true}}"#, .inputSetMuted(muted: true, holdSeconds: nil)),
            (#"{"type":"input.setMuted","id":3,"body":{"muted":false,"holdSeconds":3}}"#,
             .inputSetMuted(muted: false, holdSeconds: 3)),
            (#"{"type":"subscribe","id":4,"body":{"topics":["input"]}}"#, .subscribe([.input])),
        ]
        for (json, expected) in ok {
            XCTAssertEqual(try ControlRequest.parse(line(json)).result.get(), expected, json)
        }
        let bad = [
            #"{"type":"input.setMuted","id":5,"body":{"muted":true,"holdSeconds":3}}"#,    // a lease only opens
            #"{"type":"input.setMuted","id":6,"body":{"muted":false,"holdSeconds":0}}"#,
            #"{"type":"input.setMuted","id":7,"body":{"muted":false,"holdSeconds":11}}"#,
            #"{"type":"input.setMuted","id":8,"body":{"muted":"no"}}"#,
            #"{"type":"input.setMuted","id":9}"#,
        ]
        for json in bad {
            guard case .failure(let code) = ControlRequest.parse(line(json)).result else {
                return XCTFail("accepted: \(json)")
            }
            XCTAssertEqual(code, .badMessage, json)
        }
    }

    func testSessionPassesItsIDAndReportsClose() throws {
        let target = MicTarget()
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(line(#"{"type":"hello","id":0,"body":{"api":{"min":1,"max":1}}}"#))
        let reply = try object(session.handle(line(
            #"{"type":"input.setMuted","id":1,"body":{"muted":false,"holdSeconds":3}}"#)).lines[0])
        XCTAssertEqual(reply["type"] as? String, "input.setMuted")
        let input = try XCTUnwrap((reply["body"] as? [String: Any])?["input"] as? [String: Any])
        XCTAssertEqual(input["muted"] as? Bool, false)
        XCTAssertEqual(input["held"] as? Bool, true)
        XCTAssertEqual(target.calls, ["hold \(session.id) 3.0"])
        session.closed()
        XCTAssertEqual(target.calls.last, "closed \(session.id)")
        XCTAssertNotEqual(ControlSession(target: target).id, session.id)
    }

    func testTargetWithoutMicrophoneSaysNotSupported() throws {
        let target = FakeTarget()  // the session holds its target weakly
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(line(#"{"type":"hello","id":0,"body":{"api":{"min":1,"max":1}}}"#))
        let reply = try object(session.handle(line(#"{"type":"input.setMuted","id":1,"body":{"muted":true}}"#)).lines[0])
        XCTAssertEqual((reply["body"] as? [String: Any])?["code"] as? String, "not_supported")
        withExtendedLifetime(target) {}
    }
}

@MainActor
private final class MicTarget: ControlTarget {
    var input = ControlInput(name: "MacBook Mikrofonu", muted: true, canMute: true, held: false)
    var calls: [String] = []
    var controlApps: [ControlApp] { [] }
    var controlOutput: ControlOutput { ControlOutput(name: nil, volume: nil, muted: false, canSetVolume: false, canMute: false) }
    var controlDevices: [ControlDevice] { [] }
    var controlInput: ControlInput { input }
    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func setInputMuted(_ muted: Bool, holdSeconds: Double?, session: Int) -> Result<ControlInput, ControlErrorCode> {
        calls.append(holdSeconds.map { "hold \(session) \($0)" } ?? "muted \(session) \(muted)")
        input.muted = muted
        input.held = holdSeconds != nil
        return .success(input)
    }
    func sessionClosed(_ session: Int) { calls.append("closed \(session)") }
}
