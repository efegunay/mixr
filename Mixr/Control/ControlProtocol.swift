import Foundation

/// Mixr's local control API: lets another app of the same user (deckOS's DeckHost) read and set
/// per-app volume, mute and output, and the system output volume. Contract: deckOS
/// `docs/protocol.md` section 9; security: deckOS `docs/security.md` section 8.
///
/// Transport: a Unix domain socket in Mixr's Application Support folder (no network port),
/// one JSON object per line. Mixr stays the only owner of audio: the API only calls the same
/// controller methods the menu uses.
///
/// This file is pure Foundation (no Core Audio), so the wire format is easy to test.
enum ControlAPI {
    /// API version this build speaks. A client sends `hello` with the range it supports.
    static let version = 1
    /// Longest accepted line, newline included. A longer line closes the connection.
    static let maxLineBytes = 64 * 1024
    /// Most connections at once (DeckHost needs one).
    static let maxConnections = 4
    /// Longest `appID` / `outputUID` / client name accepted in a request.
    static let maxStringBytes = 512

    /// `~/Library/Application Support/Mixr/control.sock`.
    static var defaultSocketURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Mixr", isDirectory: true)
            .appendingPathComponent("control.sock", isDirectory: false)
    }
}

/// Error codes sent in `{"type":"error","re":<id>,"body":{"code":...}}`.
enum ControlErrorCode: String, Codable, Equatable, Error {
    /// Not JSON, missing or wrong-typed fields, a request before `hello`.
    case badMessage = "bad_message"
    /// A `type` this build does not know.
    case unknownType = "unknown_type"
    /// The `appID` is not playing audio right now (Mixr can only change playing apps).
    case appNotRunning = "app_not_running"
    /// The `outputUID` is not a connected output device.
    case deviceNotFound = "device_not_found"
    /// Mixr lacks the System Audio Recording permission, so it cannot change apps.
    case permissionDenied = "permission_denied"
    /// The output device has no settable volume or mute.
    case notSupported = "not_supported"
    /// The client's `hello` range does not include `ControlAPI.version`.
    case versionUnsupported = "version_unsupported"
}

enum ControlTopic: String, Codable, CaseIterable {
    case apps, output, devices, input
}

/// One app playing audio, as the API shows it.
struct ControlApp: Codable, Equatable {
    /// Mixr's `AudioApp.id`: the bundle ID when known, otherwise `pid:<n>`.
    var appID: String
    var name: String
    var bundleID: String?
    /// 0...1, where 1 is the app's own level.
    var volume: Float
    var muted: Bool
    /// Chosen output device; nil follows the system output.
    var outputUID: String?
}

/// The system default output device.
struct ControlOutput: Codable, Equatable {
    var name: String?
    /// 0...1; nil when there is no output or it has no volume control.
    var volume: Float?
    var muted: Bool
    var canSetVolume: Bool
    var canMute: Bool
}

/// The system default input device (microphone), for push-to-talk (deckOS protocol.md 9.2).
struct ControlInput: Codable, Equatable {
    var name: String?
    var muted: Bool
    /// The device has a settable input mute; false = `not_supported` for `input.setMuted`.
    var canMute: Bool
    /// A push-to-talk hold keeps it unmuted right now (`InputHold`).
    var held: Bool
}

/// What a spectrum lease delivers (deckOS protocol.md 9.2 `spectrum.*`): `spectrum.frame` events
/// with `bands` levels 0...255 for `floorDB`...0 dBFS, bands spaced evenly in octaves.
struct ControlSpectrum: Codable, Equatable {
    var appID: String
    var bands: Int
    var lowHz: Double
    var highHz: Double
    var floorDB: Double
    var fps: Int
}

struct ControlDevice: Codable, Equatable {
    var uid: String
    var name: String
}

/// A request from a client, already checked for types and sizes.
enum ControlRequest: Equatable {
    case hello(minVersion: Int, maxVersion: Int, client: String?)
    case appsList
    case appSetVolume(appID: String, volume: Float)
    case appSetMuted(appID: String, muted: Bool)
    case appSetOutput(appID: String, outputUID: String?)
    case outputGet
    case outputSetVolume(Float)
    case outputSetMuted(Bool)
    case devicesList
    case subscribe(Set<ControlTopic>)
    case inputGet
    /// `holdSeconds` only with `muted == false`: a push-to-talk lease (`InputHold`). `holdID`
    /// (only with `holdSeconds`) names the press: the same id renews, a larger one is a new press.
    case inputSetMuted(muted: Bool, holdSeconds: Double?, holdID: Int? = nil)
    /// Starts or renews this connection's spectrum lease (0 < seconds ≤ 10).
    case spectrumStart(appID: String, leaseSeconds: Double)
    case spectrumStop

    /// The request's wire `type`, echoed in the reply.
    var type: String {
        switch self {
        case .hello: return "hello"
        case .appsList: return "apps.list"
        case .appSetVolume: return "app.setVolume"
        case .appSetMuted: return "app.setMuted"
        case .appSetOutput: return "app.setOutput"
        case .outputGet: return "output.get"
        case .outputSetVolume: return "output.setVolume"
        case .outputSetMuted: return "output.setMuted"
        case .devicesList: return "devices.list"
        case .subscribe: return "subscribe"
        case .inputGet: return "input.get"
        case .inputSetMuted: return "input.setMuted"
        case .spectrumStart: return "spectrum.start"
        case .spectrumStop: return "spectrum.stop"
        }
    }

    /// Result of reading one line: the request `id` (when it could be read) and the request or
    /// the error to answer with.
    struct Parsed {
        var id: Int?
        var result: Result<ControlRequest, ControlErrorCode>
    }

    private struct Header: Decodable {
        var type: String
        var id: Int?
    }

    private struct Envelope<Body: Decodable>: Decodable {
        var body: Body
    }

    /// Any JSON object (fields are ignored); anything else fails.
    private struct Empty: Decodable {
        private struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        init(from decoder: Decoder) throws { _ = try decoder.container(keyedBy: AnyKey.self) }
    }
    private struct HelloBody: Decodable {
        struct Range: Decodable { var min: Int; var max: Int }
        var api: Range
        var client: String?
    }
    private struct AppVolumeBody: Decodable { var appID: String; var volume: Float }
    private struct AppMutedBody: Decodable { var appID: String; var muted: Bool }
    private struct AppOutputBody: Decodable {
        var appID: String
        var outputUID: String?
        private enum CodingKeys: String, CodingKey { case appID, outputUID }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            appID = try c.decode(String.self, forKey: .appID)
            // The key is required; `null` means "follow the system output".
            guard c.contains(.outputUID) else {
                throw DecodingError.keyNotFound(CodingKeys.outputUID, .init(codingPath: [], debugDescription: ""))
            }
            outputUID = try c.decodeIfPresent(String.self, forKey: .outputUID)
        }
    }
    private struct VolumeBody: Decodable { var volume: Float }
    private struct MutedBody: Decodable { var muted: Bool }
    private struct SubscribeBody: Decodable { var topics: [String] }
    private struct InputMutedBody: Decodable { var muted: Bool; var holdSeconds: Double?; var holdID: Int? }
    private struct SpectrumBody: Decodable { var appID: String; var leaseSeconds: Double }

    /// Reads one line (without the newline). Never throws: a bad line becomes `bad_message`.
    static func parse(_ line: Data) -> Parsed {
        let decoder = JSONDecoder()
        guard line.count < ControlAPI.maxLineBytes,
              let header = try? decoder.decode(Header.self, from: line) else {
            return Parsed(id: nil, result: .failure(.badMessage))
        }
        // Every request carries a non-negative integer id; the reply echoes it as `re`.
        guard let id = header.id, id >= 0 else { return Parsed(id: nil, result: .failure(.badMessage)) }

        func body<B: Decodable>(_ type: B.Type) -> B? {
            (try? decoder.decode(Envelope<B>.self, from: line))?.body
        }
        /// `body` may be left out for requests without fields.
        func noBody() -> Bool {
            body(Empty.self) != nil || (try? decoder.decode(NoBodyCheck.self, from: line))?.hasBody == false
        }

        let request: ControlRequest?
        switch header.type {
        case "hello":
            request = body(HelloBody.self).flatMap { b in
                guard b.client.map(isShort) ?? true else { return nil }
                return .hello(minVersion: b.api.min, maxVersion: b.api.max, client: b.client)
            }
        case "apps.list": request = noBody() ? .appsList : nil
        case "devices.list": request = noBody() ? .devicesList : nil
        case "output.get": request = noBody() ? .outputGet : nil
        case "input.get": request = noBody() ? .inputGet : nil
        case "input.setMuted":
            request = body(InputMutedBody.self).flatMap { b in
                // A lease only opens the microphone, and only for a short, finite time.
                if let hold = b.holdSeconds {
                    guard !b.muted, hold.isFinite, hold > 0, hold <= InputHold.maxLeaseSeconds else { return nil }
                }
                // A press id belongs to a lease and is never negative.
                if let holdID = b.holdID {
                    guard b.holdSeconds != nil, holdID >= 0 else { return nil }
                }
                return .inputSetMuted(muted: b.muted, holdSeconds: b.holdSeconds, holdID: b.holdID)
            }
        case "spectrum.start":
            request = body(SpectrumBody.self).flatMap { b in
                guard isShort(b.appID), b.leaseSeconds.isFinite, b.leaseSeconds > 0,
                      b.leaseSeconds <= SpectrumLeases.maxSeconds else { return nil }
                return .spectrumStart(appID: b.appID, leaseSeconds: b.leaseSeconds)
            }
        case "spectrum.stop": request = noBody() ? .spectrumStop : nil
        case "app.setVolume":
            request = body(AppVolumeBody.self).flatMap { b in
                guard isShort(b.appID), b.volume.isFinite else { return nil }
                return .appSetVolume(appID: b.appID, volume: b.volume)
            }
        case "app.setMuted":
            request = body(AppMutedBody.self).flatMap { b in
                isShort(b.appID) ? .appSetMuted(appID: b.appID, muted: b.muted) : nil
            }
        case "app.setOutput":
            request = body(AppOutputBody.self).flatMap { b in
                guard isShort(b.appID), b.outputUID.map(isShort) ?? true else { return nil }
                return .appSetOutput(appID: b.appID, outputUID: b.outputUID)
            }
        case "output.setVolume":
            request = body(VolumeBody.self).flatMap { $0.volume.isFinite ? .outputSetVolume($0.volume) : nil }
        case "output.setMuted":
            request = body(MutedBody.self).map { .outputSetMuted($0.muted) }
        case "subscribe":
            request = body(SubscribeBody.self).flatMap { b in
                let topics = b.topics.compactMap(ControlTopic.init(rawValue:))
                // An unknown topic is a client bug, not something to ignore quietly.
                return topics.count == b.topics.count ? .subscribe(Set(topics)) : nil
            }
        default:
            return Parsed(id: id, result: .failure(.unknownType))
        }
        guard let request else { return Parsed(id: id, result: .failure(.badMessage)) }
        return Parsed(id: id, result: .success(request))
    }

    private struct NoBodyCheck: Decodable {
        var hasBody: Bool
        private enum CodingKeys: String, CodingKey { case body }
        init(from decoder: Decoder) throws {
            hasBody = try decoder.container(keyedBy: CodingKeys.self).contains(.body)
        }
    }

    private static func isShort(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= ControlAPI.maxStringBytes
    }
}

/// Lines Mixr sends: replies (with `re`), errors and events (no `re`).
enum ControlReply {
    private struct Message<Body: Encodable>: Encodable {
        var type: String
        var re: Int?
        var body: Body
    }

    struct HelloBody: Encodable, Equatable {
        var api: Int
        var server: String
    }
    struct AppsBody: Encodable, Equatable { var apps: [ControlApp] }
    struct AppBody: Encodable, Equatable { var app: ControlApp }
    struct OutputBody: Encodable, Equatable { var output: ControlOutput }
    struct DevicesBody: Encodable, Equatable { var devices: [ControlDevice] }
    struct InputBody: Encodable, Equatable { var input: ControlInput }
    struct TopicsBody: Encodable, Equatable { var topics: [ControlTopic] }
    struct ErrorBody: Encodable, Equatable { var code: ControlErrorCode }
    struct SpectrumBody: Encodable, Equatable { var spectrum: ControlSpectrum }
    struct EmptyBody: Encodable, Equatable {}
    struct SpectrumFrameBody: Encodable, Equatable {
        var appID: String
        var levels: [UInt8]
    }

    /// One JSON object plus the newline.
    static func line<Body: Encodable>(type: String, re: Int?, body: Body) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding Mixr's own plain value types cannot fail.
        var data = (try? encoder.encode(Message(type: type, re: re, body: body))) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    static func error(_ code: ControlErrorCode, re: Int?) -> Data {
        line(type: "error", re: re, body: ErrorBody(code: code))
    }
}

/// Splits a byte stream into lines. Returns nil once a line grows past `ControlAPI.maxLineBytes`
/// without a newline; the connection is then closed.
struct ControlLineBuffer {
    private var pending = Data()

    mutating func append(_ bytes: Data) -> [Data]? {
        pending.append(bytes)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            var line = pending[pending.startIndex..<newline]
            if line.count >= ControlAPI.maxLineBytes { return nil }
            if line.last == 0x0D { line = line.dropLast() }    // tolerate CRLF
            if !line.isEmpty { lines.append(Data(line)) }
            pending = Data(pending[pending.index(after: newline)...])
        }
        if pending.count >= ControlAPI.maxLineBytes { return nil }
        return lines
    }
}
