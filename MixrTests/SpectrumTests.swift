import XCTest
@testable import Mixr

/// The spectrum for deckOS's EQ page (deckOS docs/protocol.md 9.2 `spectrum.*`, security.md 8).
@MainActor
final class SpectrumTests: XCTestCase {
    private func line(_ json: String) -> Data { Data(json.utf8) }

    private func object(_ data: Data) throws -> [String: Any] {
        let value = try JSONSerialization.jsonObject(with: data.dropLast())
        return try XCTUnwrap(value as? [String: Any])
    }

    // MARK: Bands and levels

    func testBandsSpanTheAudibleRange() {
        XCTAssertEqual(SpectrumBands.edges.count, SpectrumBands.count + 1)
        XCTAssertEqual(SpectrumBands.edges.first!, 20, accuracy: 1e-9)
        XCTAssertEqual(SpectrumBands.edges.last!, 20000, accuracy: 1e-6)
        XCTAssertEqual(SpectrumBands.level(0), 255)
        XCTAssertEqual(SpectrumBands.level(-90), 0)
        XCTAssertEqual(SpectrumBands.level(-200), 0)
        XCTAssertEqual(SpectrumBands.level(12), 255)
        XCTAssertEqual(SpectrumBands.level(.nan), 0)
        XCTAssertEqual(SpectrumBands.level(-45), 128)
    }

    func testFullScaleSinePeaksInItsBand() throws {
        let analyzer = try XCTUnwrap(SpectrumAnalyzer())
        let rate = 48000.0, hz = 1000.0
        let samples = (0..<SpectrumAnalyzer.size).map { Float32(sin(2 * .pi * hz * Double($0) / rate)) }
        let levels = analyzer.levels(of: samples, sampleRate: rate)
        XCTAssertEqual(levels.count, SpectrumBands.count)
        let band = try XCTUnwrap(SpectrumBands.edges.indices.dropLast().first {
            SpectrumBands.edges[$0] <= hz && hz < SpectrumBands.edges[$0 + 1]
        })
        XCTAssertEqual(levels.firstIndex(of: levels.max()!), band)
        XCTAssertGreaterThan(levels[band], SpectrumBands.level(-3), "about 0 dBFS")
        XCTAssertLessThan(levels[0], SpectrumBands.level(-60), "far from the tone: low")
        XCTAssertEqual(analyzer.levels(of: [Float32](repeating: 0, count: SpectrumAnalyzer.size), sampleRate: rate),
                       [UInt8](repeating: 0, count: SpectrumBands.count), "silence")
    }

    // MARK: Ring

    func testRingGivesTheLatestSamplesOnceFull() {
        let ring = SpectrumRing()
        var out = [Float32](repeating: -1, count: 4)
        XCTAssertFalse(out.withUnsafeMutableBufferPointer { ring.copyLatest(into: $0.baseAddress!, count: 4) })
        ring.append(frames: 3) { Float32($0) }
        ring.append(frames: 3) { Float32($0 + 3) }
        XCTAssertTrue(out.withUnsafeMutableBufferPointer { ring.copyLatest(into: $0.baseAddress!, count: 4) })
        XCTAssertEqual(out, [2, 3, 4, 5])
        ring.append(frames: SpectrumRing.capacity + 1) { Float32($0) }
        XCTAssertTrue(out.withUnsafeMutableBufferPointer { ring.copyLatest(into: $0.baseAddress!, count: 4) })
        XCTAssertEqual(out, [Float32(SpectrumRing.capacity - 3), Float32(SpectrumRing.capacity - 2),
                             Float32(SpectrumRing.capacity - 1), Float32(SpectrumRing.capacity)], "wraps around")
    }

    // MARK: Leases

    func testLeasesEndWhenNotRenewed() {
        var leases = SpectrumLeases()
        let t0 = Date(timeIntervalSince1970: 1000)
        leases.start(session: 1, appID: "fl", seconds: 2, now: t0)
        leases.start(session: 2, appID: "fl", seconds: 60, now: t0)
        XCTAssertEqual(leases.sessions(watching: "fl"), [1, 2])
        leases.expire(now: t0.addingTimeInterval(3))
        XCTAssertEqual(leases.sessions(watching: "fl"), [2])
        leases.expire(now: t0.addingTimeInterval(SpectrumLeases.maxSeconds + 0.1))
        XCTAssertTrue(leases.appIDs.isEmpty, "a lease never lasts past the cap")
    }

    func testOneAppPerConnection() {
        var leases = SpectrumLeases()
        let now = Date()
        leases.start(session: 1, appID: "fl", seconds: 5, now: now)
        leases.start(session: 1, appID: "music", seconds: 5, now: now)
        XCTAssertEqual(leases.appIDs, ["music"])
        leases.stop(session: 1)
        XCTAssertTrue(leases.appIDs.isEmpty)
    }

    // MARK: Wire

    func testParsesSpectrumRequests() {
        XCTAssertEqual(try? ControlRequest.parse(line(
            #"{"type":"spectrum.start","id":3,"body":{"appID":"com.image-line.flstudio","leaseSeconds":5}}"#)).result.get(),
            .spectrumStart(appID: "com.image-line.flstudio", leaseSeconds: 5))
        XCTAssertEqual(try? ControlRequest.parse(line(#"{"type":"spectrum.stop","id":4}"#)).result.get(), .spectrumStop)
        let bad = [
            #"{"type":"spectrum.start","id":1,"body":{"appID":"a","leaseSeconds":0}}"#,
            #"{"type":"spectrum.start","id":1,"body":{"appID":"a","leaseSeconds":10.5}}"#,
            #"{"type":"spectrum.start","id":1,"body":{"appID":"a","leaseSeconds":-1}}"#,
            #"{"type":"spectrum.start","id":1,"body":{"appID":"","leaseSeconds":5}}"#,
            #"{"type":"spectrum.start","id":1,"body":{"appID":"a"}}"#,
            #"{"type":"spectrum.start","id":1,"body":{"appID":"a","leaseSeconds":"5"}}"#,
        ]
        for json in bad {
            XCTAssertEqual(ControlRequest.parse(line(json)).result, .failure(.badMessage), json)
        }
    }

    func testSessionStartsAndStopsItsLease() throws {
        let target = SpectrumTarget()
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(line(#"{"type":"hello","id":1,"body":{"api":{"min":1,"max":1}}}"#))
        let started = session.handle(line(#"{"type":"spectrum.start","id":2,"body":{"appID":"fl","leaseSeconds":5}}"#))
        let body = try XCTUnwrap(try object(started.lines[0])["body"] as? [String: Any])
        let spectrum = try XCTUnwrap(body["spectrum"] as? [String: Any])
        XCTAssertEqual(spectrum["bands"] as? Int, SpectrumBands.count)
        XCTAssertEqual(target.calls, ["start fl 5.0 \(session.id)"])
        let missing = session.handle(line(#"{"type":"spectrum.start","id":3,"body":{"appID":"x","leaseSeconds":5}}"#))
        XCTAssertEqual((try object(missing.lines[0])["body"] as? [String: Any])?["code"] as? String, "app_not_running")
        _ = session.handle(line(#"{"type":"spectrum.stop","id":4}"#))
        session.closed()
        XCTAssertEqual(target.calls.suffix(2), ["stop \(session.id)", "closed \(session.id)"])
    }

    func testOlderTargetsSayNotSupported() throws {
        // The session holds its target weakly: keep it alive for the test.
        let target = FakeTarget()
        let session = ControlSession(target: target, serverName: "Mixr/test")
        _ = session.handle(line(#"{"type":"hello","id":1,"body":{"api":{"min":1,"max":1}}}"#))
        let reply = session.handle(line(#"{"type":"spectrum.start","id":2,"body":{"appID":"a","leaseSeconds":5}}"#))
        let first = try XCTUnwrap(reply.lines.first)
        XCTAssertEqual((try object(first)["body"] as? [String: Any])?["code"] as? String, "not_supported")
    }

    func testFrameLineCarriesOnlyLevels() throws {
        let data = ControlReply.line(type: "spectrum.frame", re: nil,
                                     body: ControlReply.SpectrumFrameBody(appID: "fl", levels: [0, 128, 255]))
        let json = try object(data)
        XCTAssertEqual(json["type"] as? String, "spectrum.frame")
        let body = try XCTUnwrap(json["body"] as? [String: Any])
        XCTAssertEqual(body["levels"] as? [Int], [0, 128, 255])
        XCTAssertEqual(Set(body.keys), ["appID", "levels"])
    }
}

@MainActor
private final class SpectrumTarget: ControlTarget {
    var calls: [String] = []
    var controlApps: [ControlApp] { [] }
    var controlOutput: ControlOutput { ControlOutput(name: nil, volume: nil, muted: false, canSetVolume: false, canMute: false) }
    var controlDevices: [ControlDevice] { [] }
    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode> { .failure(.appNotRunning) }
    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode> { .failure(.notSupported) }
    func sessionClosed(_ session: Int) { calls.append("closed \(session)") }

    func startSpectrum(appID: String, leaseSeconds: Double, session: Int) -> Result<ControlSpectrum, ControlErrorCode> {
        guard appID == "fl" else { return .failure(.appNotRunning) }
        calls.append("start \(appID) \(leaseSeconds) \(session)")
        return .success(ControlSpectrum(appID: appID, bands: SpectrumBands.count, lowHz: 20, highHz: 20000,
                                        floorDB: -90, fps: 20))
    }

    func stopSpectrum(session: Int) { calls.append("stop \(session)") }
}
