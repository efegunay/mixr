import XCTest
@testable import Mixr

/// Wire format and session rules of the control API (deckOS docs/protocol.md section 9).
@MainActor
final class ControlProtocolTests: XCTestCase {
    private func line(_ json: String) -> Data { Data(json.utf8) }

    private func object(_ data: Data) throws -> [String: Any] {
        XCTAssertEqual(data.last, 0x0A, "every reply ends with a newline")
        let value = try JSONSerialization.jsonObject(with: data.dropLast())
        return try XCTUnwrap(value as? [String: Any])
    }

    private func code(_ data: Data) throws -> String? {
        let body = try object(data)["body"] as? [String: Any]
        return body?["code"] as? String
    }

    // MARK: Parsing

    func testParsesEveryRequest() {
        let cases: [(String, ControlRequest)] = [
            (#"{"type":"hello","id":1,"body":{"api":{"min":1,"max":2},"client":"DeckHost/0.1"}}"#,
             .hello(minVersion: 1, maxVersion: 2, client: "DeckHost/0.1")),
            (#"{"type":"apps.list","id":2,"body":{}}"#, .appsList),
            (#"{"type":"apps.list","id":2}"#, .appsList),
            (#"{"type":"devices.list","id":3}"#, .devicesList),
            (#"{"type":"output.get","id":3}"#, .outputGet),
            (#"{"type":"app.setVolume","id":4,"body":{"appID":"com.apple.Music","volume":0.25}}"#,
             .appSetVolume(appID: "com.apple.Music", volume: 0.25)),
            (#"{"type":"app.setMuted","id":5,"body":{"appID":"pid:42","muted":true}}"#,
             .appSetMuted(appID: "pid:42", muted: true)),
            (#"{"type":"app.setOutput","id":6,"body":{"appID":"a","outputUID":null}}"#,
             .appSetOutput(appID: "a", outputUID: nil)),
            (#"{"type":"app.setOutput","id":6,"body":{"appID":"a","outputUID":"BuiltIn"}}"#,
             .appSetOutput(appID: "a", outputUID: "BuiltIn")),
            (#"{"type":"output.setVolume","id":7,"body":{"volume":1}}"#, .outputSetVolume(1)),
            (#"{"type":"output.setMuted","id":8,"body":{"muted":false}}"#, .outputSetMuted(false)),
            (#"{"type":"subscribe","id":9,"body":{"topics":["apps","output"]}}"#, .subscribe([.apps, .output])),
        ]
        for (json, expected) in cases {
            let parsed = ControlRequest.parse(line(json))
            XCTAssertEqual(try? parsed.result.get(), expected, json)
            XCTAssertNotNil(parsed.id, json)
        }
    }

    func testRejectsMalformedRequests() {
        let bad = [
            "not json",
            "[]",
            #"{"type":"apps.list"}"#,                                       // no id
            #"{"type":"apps.list","id":-1}"#,                               // negative id
            #"{"type":"apps.list","id":"1"}"#,                              // id not a number
            #"{"type":"apps.list","id":1,"body":5}"#,                       // body not an object
            #"{"type":"app.setVolume","id":1,"body":{"appID":"a"}}"#,       // missing volume
            #"{"type":"app.setVolume","id":1,"body":{"appID":"a","volume":"0.5"}}"#,
            #"{"type":"app.setVolume","id":1,"body":{"appID":"","volume":0.5}}"#,
            #"{"type":"app.setMuted","id":1,"body":{"appID":"a","muted":1}}"#,   // number, not bool
            #"{"type":"app.setOutput","id":1,"body":{"appID":"a"}}"#,       // outputUID key required
            #"{"type":"subscribe","id":1,"body":{"topics":["apps","files"]}}"#,
            #"{"type":"hello","id":1,"body":{"api":{"min":1}}}"#,
        ]
        for json in bad {
            guard case .failure(let code) = ControlRequest.parse(line(json)).result else {
                XCTFail("accepted: \(json)")
                continue
            }
            XCTAssertEqual(code, .badMessage, json)
        }
    }

    func testRejectsOverlongStrings() {
        let long = String(repeating: "a", count: ControlAPI.maxStringBytes + 1)
        let json = #"{"type":"app.setMuted","id":1,"body":{"appID":"\#(long)","muted":true}}"#
        XCTAssertEqual(ControlRequest.parse(line(json)).result, .failure(.badMessage))
        let ok = String(repeating: "a", count: ControlAPI.maxStringBytes)
        let json2 = #"{"type":"app.setMuted","id":1,"body":{"appID":"\#(ok)","muted":true}}"#
        XCTAssertEqual(ControlRequest.parse(line(json2)).result, .success(.appSetMuted(appID: ok, muted: true)))
    }

    func testUnknownTypeKeepsID() {
        let parsed = ControlRequest.parse(line(#"{"type":"script.run","id":12,"body":{"command":"ls"}}"#))
        XCTAssertEqual(parsed.id, 12)
        XCTAssertEqual(parsed.result, .failure(.unknownType))
    }

    // MARK: Framing

    func testLineBufferSplitsAndJoins() throws {
        var buffer = ControlLineBuffer()
        XCTAssertEqual(buffer.append(Data("{\"a\":1}\n{\"b\"".utf8)), [Data("{\"a\":1}".utf8)])
        XCTAssertEqual(buffer.append(Data(":2}\r\n\n".utf8)), [Data("{\"b\":2}".utf8)])
        XCTAssertEqual(buffer.append(Data()), [])
    }

    func testLineBufferRejectsOverlongLine() {
        var buffer = ControlLineBuffer()
        XCTAssertNotNil(buffer.append(Data(repeating: 0x61, count: ControlAPI.maxLineBytes - 1)))
        XCTAssertNil(buffer.append(Data([0x61])))

        var complete = ControlLineBuffer()
        var long = Data(repeating: 0x61, count: ControlAPI.maxLineBytes)
        long.append(0x0A)
        XCTAssertNil(complete.append(long), "a too-long line is rejected even with its newline")
    }

    // MARK: Session

    func testHelloComesFirst() throws {
        let target = FakeTarget()
        let session = ControlSession(target: target, serverName: "Mixr/test")
        let early = session.handle(line(#"{"type":"apps.list","id":1}"#))
        XCTAssertTrue(early.close)
        XCTAssertEqual(try code(early.lines[0]), "bad_message")
        XCTAssertFalse(session.isGreeted)
    }

    func testBadLineBeforeHelloCloses() throws {
        let session = ControlSession(target: FakeTarget(), serverName: "Mixr/test")
        XCTAssertTrue(session.handle(line("GET / HTTP/1.1")).close)
        let other = ControlSession(target: FakeTarget(), serverName: "Mixr/test")
        let unknown = other.handle(line(#"{"type":"foo","id":1}"#))
        XCTAssertTrue(unknown.close)
        XCTAssertEqual(try code(unknown.lines[0]), "bad_message", "anything but hello first is bad_message")
    }

    func testHelloNegotiatesVersion() throws {
        let session = ControlSession(target: FakeTarget(), serverName: "Mixr/test")
        let tooNew = session.handle(line(#"{"type":"hello","id":1,"body":{"api":{"min":2,"max":3}}}"#))
        XCTAssertTrue(tooNew.close)
        XCTAssertEqual(try code(tooNew.lines[0]), "version_unsupported")

        let session2 = ControlSession(target: FakeTarget(), serverName: "Mixr/test")
        let ok = session2.handle(line(#"{"type":"hello","id":1,"body":{"api":{"min":1,"max":3}}}"#))
        XCTAssertFalse(ok.close)
        let reply = try object(ok.lines[0])
        XCTAssertEqual(reply["type"] as? String, "hello")
        XCTAssertEqual(reply["re"] as? Int, 1)
        let body = try XCTUnwrap(reply["body"] as? [String: Any])
        XCTAssertEqual(body["api"] as? Int, 1)
        XCTAssertEqual(body["server"] as? String, "Mixr/test")

        // A second hello is an error but keeps the connection.
        let again = session2.handle(line(#"{"type":"hello","id":2,"body":{"api":{"min":1,"max":1}}}"#))
        XCTAssertFalse(again.close)
        XCTAssertEqual(try code(again.lines[0]), "bad_message")
    }

    private func greeted(_ target: FakeTarget) -> ControlSession {
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(line(#"{"type":"hello","id":0,"body":{"api":{"min":1,"max":1}}}"#))
        return session
    }

    func testListsAppsWithSettings() throws {
        let target = FakeTarget()
        let session = greeted(target)
        let reply = try object(session.handle(line(#"{"type":"apps.list","id":3}"#)).lines[0])
        XCTAssertEqual(reply["type"] as? String, "apps.list")
        XCTAssertEqual(reply["re"] as? Int, 3)
        let apps = try XCTUnwrap((reply["body"] as? [String: Any])?["apps"] as? [[String: Any]])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps[0]["appID"] as? String, "com.apple.Music")
        XCTAssertEqual(apps[0]["volume"] as? Double, 0.5)
        XCTAssertEqual(apps[0]["muted"] as? Bool, false)
    }

    func testCommandsReachTargetAndErrorsAreReported() throws {
        let target = FakeTarget()
        let session = greeted(target)
        let set = session.handle(line(#"{"type":"app.setVolume","id":4,"body":{"appID":"com.apple.Music","volume":0.8}}"#))
        XCTAssertEqual(target.calls, ["volume com.apple.Music 0.8"])
        let app = try XCTUnwrap((try object(set.lines[0])["body"] as? [String: Any])?["app"] as? [String: Any])
        XCTAssertEqual(app["volume"] as? Double, 0.8)

        let missing = session.handle(line(#"{"type":"app.setMuted","id":5,"body":{"appID":"x","muted":true}}"#))
        XCTAssertFalse(missing.close)
        XCTAssertEqual(try code(missing.lines[0]), "app_not_running")
        XCTAssertEqual(try object(missing.lines[0])["re"] as? Int, 5)

        let unknown = session.handle(line(#"{"type":"script.run","id":6}"#))
        XCTAssertFalse(unknown.close, "after hello a bad request does not close")
        XCTAssertEqual(try code(unknown.lines[0]), "unknown_type")
    }

    func testEventsOnlyForSubscribedTopics() throws {
        let target = FakeTarget()
        let session = greeted(target)
        XCTAssertNil(session.event(.apps, target: target))
        let reply = try object(session.handle(line(#"{"type":"subscribe","id":7,"body":{"topics":["output","apps"]}}"#)).lines[0])
        XCTAssertEqual((reply["body"] as? [String: Any])?["topics"] as? [String], ["apps", "output"])
        let event = try object(XCTUnwrap(session.event(.apps, target: target)))
        XCTAssertEqual(event["type"] as? String, "apps.changed")
        XCTAssertNil(event["re"])
        XCTAssertNil(session.event(.devices, target: target))
    }
}

@MainActor
final class FakeTarget: ControlTarget {
    var apps = [ControlApp(appID: "com.apple.Music", name: "Music", bundleID: "com.apple.Music",
                           volume: 0.5, muted: false, outputUID: nil)]
    var output = ControlOutput(name: "Speakers", volume: 0.4, muted: false, canSetVolume: true, canMute: true)
    var calls: [String] = []

    var controlApps: [ControlApp] { apps }
    var controlOutput: ControlOutput { output }
    var controlDevices: [ControlDevice] { [ControlDevice(uid: "BuiltIn", name: "Speakers")] }

    private func change(_ appID: String, _ edit: (inout ControlApp) -> Void) -> Result<ControlApp, ControlErrorCode> {
        guard let i = apps.firstIndex(where: { $0.appID == appID }) else { return .failure(.appNotRunning) }
        edit(&apps[i])
        return .success(apps[i])
    }

    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode> {
        calls.append("volume \(appID) \(volume)")
        return change(appID) { $0.volume = volume }
    }

    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode> {
        calls.append("muted \(appID) \(muted)")
        return change(appID) { $0.muted = muted }
    }

    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode> {
        calls.append("output \(appID) \(uid ?? "nil")")
        return change(appID) { $0.outputUID = uid }
    }

    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode> {
        output.volume = volume
        return .success(output)
    }

    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode> {
        output.muted = muted
        return .success(output)
    }
}
