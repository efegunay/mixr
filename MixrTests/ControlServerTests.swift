import Darwin
import XCTest
@testable import Mixr

/// The control API's Unix socket (deckOS docs/security.md section 8): permissions, framing
/// limits and a full request round trip over a real socket in a temporary folder.
@MainActor
final class ControlServerTests: XCTestCase {
    private var folder: URL!
    private var server: ControlServer!
    private var target: FakeTarget!

    override func setUp() async throws {
        // Short path: sun_path holds 104 bytes.
        folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("mixr-\(UUID().uuidString.prefix(8))", isDirectory: true)
        target = FakeTarget()
        let target = self.target!
        server = ControlServer(socketURL: folder.appendingPathComponent("control.sock")) {
            ControlSession(target: target, serverName: "Mixr/test")
        }
        try server.start()
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    func testFolderAndSocketPermissions() throws {
        let folderMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int)
        XCTAssertEqual(folderMode, 0o700)
        var info = stat()
        XCTAssertEqual(lstat(server.socketURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(info.st_uid, getuid())
    }

    func testRoundTrip() async throws {
        let replies = try await exchange([
            #"{"type":"hello","id":1,"body":{"api":{"min":1,"max":1},"client":"test"}}"#,
            #"{"type":"app.setMuted","id":2,"body":{"appID":"com.apple.Music","muted":true}}"#,
        ], expectLines: 2)
        XCTAssertEqual(replies.count, 2)
        XCTAssertTrue(replies[0].contains(#""type":"hello""#))
        XCTAssertTrue(replies[1].contains(#""muted":true"#))
        XCTAssertEqual(target.calls, ["muted com.apple.Music true"])
    }

    func testRequestBeforeHelloClosesConnection() async throws {
        let replies = try await exchange([#"{"type":"apps.list","id":1}"#], expectLines: 5)
        XCTAssertEqual(replies.count, 1, "one error, then the server closes")
        XCTAssertTrue(replies[0].contains("bad_message"))
    }

    func testOverlongLineClosesConnection() async throws {
        let long = String(repeating: "a", count: ControlAPI.maxLineBytes + 10)
        let replies = try await exchange([long], expectLines: 1)
        XCTAssertEqual(replies, [], "closed without an answer")
    }

    func testEventsReachSubscribers() async throws {
        let client = try TestClient(path: server.socketURL.path)
        defer { client.close() }
        try await client.send(#"{"type":"hello","id":1,"body":{"api":{"min":1,"max":1}}}"#)
        try await client.send(#"{"type":"subscribe","id":2,"body":{"topics":["apps"]}}"#)
        let first = try await client.readLines(2)
        XCTAssertEqual(first.count, 2)
        server.broadcast(.output, target: target)
        server.broadcast(.apps, target: target)
        let events = try await client.readLines(1)
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].contains(#""type":"apps.changed""#), "output was not subscribed")
    }

    func testSecondServerDoesNotStealLiveSocket() {
        let other = ControlServer(socketURL: server.socketURL) { ControlSession(target: FakeTarget()) }
        XCTAssertThrowsError(try other.start()) { XCTAssertEqual($0 as? ControlServer.StartError, .alreadyRunning) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: server.socketURL.path))
    }

    func testStaleSocketIsReplacedAndStopRemovesIt() throws {
        let path = server.socketURL.path
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        // Leave a dead socket file behind, as a crash would.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un.make(path)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        Darwin.close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertNoThrow(try server.start())
    }

    func testRefusesPathThatIsNotASocket() throws {
        server.stop()
        let path = server.socketURL.path
        FileManager.default.createFile(atPath: path, contents: Data("keep".utf8))
        XCTAssertThrowsError(try server.start()) { XCTAssertEqual($0 as? ControlServer.StartError, .pathInUse) }
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("keep".utf8))
        try FileManager.default.removeItem(atPath: path)
    }

    func testFolderThatIsASymlinkIsRefused() throws {
        server.stop()
        let real = URL(fileURLWithPath: "/tmp/mixr-real-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: real) }
        let link = URL(fileURLWithPath: "/tmp/mixr-link-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: link) }
        let other = ControlServer(socketURL: link.appendingPathComponent("c.sock")) { ControlSession(target: FakeTarget()) }
        XCTAssertThrowsError(try other.start()) { XCTAssertEqual($0 as? ControlServer.StartError, .unsafeFolder) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent("c.sock").path))
    }

    func testOpenFolderIsTightenedTo0700() throws {
        server.stop()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try server.start()
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o700)
    }

    func testClientWithoutHelloIsDropped() async throws {
        let client = try TestClient(path: server.socketURL.path)
        defer { client.close() }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(server.connectionCount, 1)
        try await Task.sleep(nanoseconds: UInt64((ControlConnection.helloTimeout + 0.5) * 1_000_000_000))
        XCTAssertEqual(server.connectionCount, 0)
    }

    func testRejectsTooLongPath() {
        let long = URL(fileURLWithPath: "/tmp/" + String(repeating: "x", count: 120) + "/c.sock")
        let other = ControlServer(socketURL: long) { ControlSession(target: FakeTarget()) }
        XCTAssertThrowsError(try other.start()) { XCTAssertEqual($0 as? ControlServer.StartError, .pathTooLong) }
    }

    func testConnectionLimit() async throws {
        var clients: [TestClient] = []
        defer { clients.forEach { $0.close() } }
        for _ in 0..<(ControlAPI.maxConnections + 1) {
            clients.append(try TestClient(path: server.socketURL.path))
        }
        // Let the main queue accept them.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(server.connectionCount, ControlAPI.maxConnections)
    }

    /// Sends lines from a fresh client, then reads up to `expectLines` lines or until the
    /// server closes (1 s timeout).
    private func exchange(_ lines: [String], expectLines: Int) async throws -> [String] {
        let client = try TestClient(path: server.socketURL.path)
        defer { client.close() }
        for line in lines { try await client.send(line) }
        return try await client.readLines(expectLines)
    }
}

extension sockaddr_un {
    static func make(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        return address
    }
}

/// A blocking client used off the main thread, so the server (main queue) keeps running.
final class TestClient: @unchecked Sendable {
    private let fd: Int32

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un.make(path)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes on a background thread: the server reads on the main queue, so a large blocking
    /// write from the main thread would never finish.
    func send(_ line: String) async throws {
        let fd = self.fd
        let data = Array((line + "\n").utf8)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                var offset = 0
                while offset < data.count {
                    let n = data[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                    // The server may close before reading everything (overlong line).
                    guard n > 0 else { break }
                    offset += n
                }
                continuation.resume()
            }
        }
    }

    /// Reads on a background thread: up to `count` lines, stopping early on close or timeout.
    func readLines(_ count: Int) async throws -> [String] {
        let fd = self.fd
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var lines: [String] = []
                var pending = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while lines.count < count {
                    let n = Darwin.read(fd, &buffer, buffer.count)
                    guard n > 0 else { break }
                    pending.append(contentsOf: buffer[0..<n])
                    while let i = pending.firstIndex(of: 0x0A), lines.count < count {
                        lines.append(String(decoding: pending[pending.startIndex..<i], as: UTF8.self))
                        pending = Data(pending[pending.index(after: i)...])
                    }
                }
                continuation.resume(returning: lines)
            }
        }
    }

    func close() { Darwin.close(fd) }
}
