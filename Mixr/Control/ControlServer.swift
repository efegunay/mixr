import Darwin
import Foundation
import os

/// Listens on the control API's Unix domain socket (deckOS docs/security.md section 8):
///
/// - The socket lives in a folder Mixr owns with mode 0700; the socket itself is 0600. No
///   TCP or loopback port is ever opened.
/// - Every connection's peer user is read with `getpeereid` (`LOCAL_PEERCRED` underneath); a
///   peer that is not this user is closed at once.
/// - Lines longer than 64 KiB, more than `ControlAPI.maxConnections` clients, or a client that
///   stops reading (1 MiB unsent) close the connection.
///
/// Runs on the main queue, like the rest of Mixr, so sessions call the controllers directly.
@MainActor
final class ControlServer {
    enum StartError: Error, Equatable {
        case pathTooLong
        /// The folder exists but is not a directory owned by this user.
        case unsafeFolder
        /// Something that is not a socket is at the socket path; it is left alone.
        case pathInUse
        /// Another Mixr already answers on the socket.
        case alreadyRunning
        case posix(String, Int32)
    }

    let socketURL: URL
    private let makeSession: () -> ControlSession
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var acceptPaused = false
    private var connections: [Int32: ControlConnection] = [:]
    /// Inode of the socket file this server created, so `stop` never removes another's socket.
    private var socketInode: ino_t = 0
    private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "ControlServer")

    /// Bytes waiting to be written before a slow client is dropped.
    static let maxUnsentBytes = 1024 * 1024

    init(socketURL: URL = ControlAPI.defaultSocketURL, makeSession: @escaping () -> ControlSession) {
        self.socketURL = socketURL
        self.makeSession = makeSession
    }

    var isRunning: Bool { listenFD >= 0 }
    var connectionCount: Int { connections.count }

    func start() throws {
        guard !isRunning else { return }
        let path = socketURL.path
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw StartError.pathTooLong }

        try prepareFolder(socketURL.deletingLastPathComponent())
        try clearStaleSocket(at: path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.posix("socket", errno) }
        var ok = false
        defer { if !ok { Darwin.close(fd) } }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw StartError.posix("bind", errno) }
        // The folder is already 0700, so the short window before chmod exposes nothing.
        guard chmod(path, 0o600) == 0 else {
            let error = errno
            unlink(path)
            throw StartError.posix("chmod", error)
        }
        var info = stat()
        if lstat(path, &info) == 0 { socketInode = info.st_ino }
        guard listen(fd, 8) == 0 else {
            let error = errno
            unlink(path)
            throw StartError.posix("listen", error)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptPending() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        acceptSource = source
        listenFD = fd
        ok = true
        logger.notice("Control API listening")
    }

    func stop() {
        guard isRunning else { return }
        for connection in Array(connections.values) { connection.close() }
        connections.removeAll()
        resumeAccepting()     // a suspended source cannot be cancelled
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        // Remove the socket only if it is still the one this server made.
        var info = stat()
        if lstat(socketURL.path, &info) == 0, info.st_ino == socketInode { unlink(socketURL.path) }
        socketInode = 0
    }

    /// Sends the event line to every connection subscribed to `topic`.
    func broadcast(_ topic: ControlTopic, target: ControlTarget) {
        var line: Data?
        for connection in Array(connections.values) where connection.session.isGreeted {
            guard connection.session.topics.contains(topic) else { continue }
            if line == nil { line = ControlSession.eventLine(topic, target: target) }
            if let line { connection.write(line) }
        }
    }

    /// Sends a line to one greeted connection (a spectrum frame to the client that leased it).
    func send(_ line: Data, toSession id: Int) {
        for connection in connections.values where connection.session.id == id && connection.session.isGreeted {
            connection.write(line)
        }
    }

    private func resumeAccepting() {
        guard acceptPaused else { return }
        acceptPaused = false
        acceptSource?.resume()
    }

    // MARK: Setup

    /// Creates the folder with 0700 and makes sure it is a real directory owned by this user.
    private func prepareFolder(_ folder: URL) throws {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else {
            throw StartError.unsafeFolder
        }
        if info.st_mode & 0o777 != 0o700, chmod(folder.path, 0o700) != 0 {
            throw StartError.posix("chmod folder", errno)
        }
    }

    /// A socket left behind by a crash is removed; a live one means another Mixr runs.
    private func clearStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw StartError.pathInUse }
        if Self.canConnect(path) { throw StartError.alreadyRunning }
        unlink(path)
    }

    private static func canConnect(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    // MARK: Connections

    private func acceptPending() {
        while listenFD >= 0 {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else {
                let error = errno
                if error == EAGAIN || error == EWOULDBLOCK || error == EINTR { return }
                // E.g. EMFILE: the connection stays queued and the source would fire again at
                // once; pause accepting for a second instead of spinning.
                logger.error("Control API accept failed: \(error)")
                guard !acceptPaused else { return }
                acceptPaused = true
                acceptSource?.suspend()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    MainActor.assumeIsolated { self?.resumeAccepting() }
                }
                return
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var uid = uid_t.max
            var gid = gid_t.max
            guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
                logger.notice("Control API refused a connection from another user")
                Darwin.close(fd)
                continue
            }
            guard connections.count < ControlAPI.maxConnections else {
                logger.notice("Control API refused a connection: too many clients")
                Darwin.close(fd)
                continue
            }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let connection = ControlConnection(fd: fd, session: makeSession())
            connection.onClose = { [weak self] in self?.connections[fd] = nil }
            connections[fd] = connection
            connection.start()
        }
    }
}

/// One accepted client: reads lines into its session and writes the answers.
@MainActor
final class ControlConnection {
    let session: ControlSession
    var onClose: () -> Void = {}

    private let fd: Int32
    private var lines = ControlLineBuffer()
    private var unsent = Data()
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeSuspended = true
    private var closed = false

    init(fd: Int32, session: ControlSession) {
        self.fd = fd
        self.session = session
    }

    /// A client that has not sent `hello` by then is closed, so idle clients cannot hold the
    /// connection slots (security.md 8).
    static let helloTimeout: TimeInterval = 5

    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.helloTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.session.isGreeted else { return }
                self.close()
            }
        }
        let fd = self.fd
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        read.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
        let write = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: .main)
        write.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flush() } }
        // The descriptor is closed once both sources are cancelled (both handlers run on main).
        var remaining = 2
        let release = { remaining -= 1; if remaining == 0 { Darwin.close(fd) } }
        read.setCancelHandler(handler: release)
        write.setCancelHandler(handler: release)
        readSource = read
        writeSource = write
        read.resume()
    }

    func write(_ data: Data) {
        guard !closed else { return }
        unsent.append(data)
        guard unsent.count <= ControlServer.maxUnsentBytes else { return close() }
        flush()
    }

    func close() {
        guard !closed else { return }
        closed = true
        if writeSuspended { writeSource?.resume() }    // a suspended source cannot be cancelled
        writeSource?.cancel()
        readSource?.cancel()
        writeSource = nil
        readSource = nil
        session.closed()
        onClose()
    }

    private var closeAfterFlush = false

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while !closed {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                guard let complete = lines.append(Data(buffer[0..<count])) else { return close() }
                for line in complete where !closed && !closeAfterFlush {
                    let output = session.handle(line)
                    for reply in output.lines { write(reply) }
                    if output.close {
                        closeAfterFlush = true
                        if unsent.isEmpty { close() }
                    }
                }
                if closeAfterFlush { return }
            } else if count == 0 {
                return close()      // peer closed
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
                return close()
            }
        }
    }

    private func flush() {
        while !closed, !unsent.isEmpty {
            let written = unsent.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written > 0 {
                unsent.removeFirst(written)
            } else if written < 0, errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                break
            } else {
                return close()
            }
        }
        guard !closed else { return }
        if unsent.isEmpty {
            if !writeSuspended { writeSource?.suspend(); writeSuspended = true }
            if closeAfterFlush { close() }
        } else if writeSuspended {
            writeSource?.resume()
            writeSuspended = false
        }
    }
}
