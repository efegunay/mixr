import Foundation

/// What the control API can read and change. `ControlService` implements it with Mixr's own
/// controllers (the same calls the menu makes); tests use a fake.
@MainActor
protocol ControlTarget: AnyObject {
    /// Apps playing audio right now, with their settings.
    var controlApps: [ControlApp] { get }
    var controlOutput: ControlOutput { get }
    var controlDevices: [ControlDevice] { get }
    func setVolume(_ volume: Float, appID: String) -> Result<ControlApp, ControlErrorCode>
    func setMuted(_ muted: Bool, appID: String) -> Result<ControlApp, ControlErrorCode>
    func setOutput(_ uid: String?, appID: String) -> Result<ControlApp, ControlErrorCode>
    func setOutputVolume(_ volume: Float) -> Result<ControlOutput, ControlErrorCode>
    func setOutputMuted(_ muted: Bool) -> Result<ControlOutput, ControlErrorCode>
}

/// One client connection's protocol state: `hello` first, then requests; which event topics it
/// subscribed to. No I/O: `ControlServer` feeds it lines and writes what it returns.
@MainActor
final class ControlSession {
    struct Output: Equatable {
        var lines: [Data] = []
        /// Close the connection after writing `lines`.
        var close = false
    }

    private(set) var isGreeted = false
    private(set) var topics: Set<ControlTopic> = []
    private weak var target: ControlTarget?
    private let serverName: String

    init(target: ControlTarget, serverName: String = ControlSession.defaultServerName) {
        self.target = target
        self.serverName = serverName
    }

    nonisolated static var defaultServerName: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return "Mixr/\(version)"
    }

    func handle(_ line: Data) -> Output {
        let parsed = ControlRequest.parse(line)
        let request: ControlRequest
        switch parsed.result {
        case .failure(let code):
            // Before `hello` nothing else is accepted; the client is not speaking this API.
            guard isGreeted else { return Output(lines: [ControlReply.error(.badMessage, re: parsed.id)], close: true) }
            return Output(lines: [ControlReply.error(code, re: parsed.id)])
        case .success(let r):
            request = r
        }
        if case .hello(let low, let high, _) = request {
            guard !isGreeted else { return Output(lines: [ControlReply.error(.badMessage, re: parsed.id)]) }
            guard low <= ControlAPI.version, ControlAPI.version <= high else {
                return Output(lines: [ControlReply.error(.versionUnsupported, re: parsed.id)], close: true)
            }
            isGreeted = true
            let body = ControlReply.HelloBody(api: ControlAPI.version, server: serverName)
            return Output(lines: [ControlReply.line(type: "hello", re: parsed.id, body: body)])
        }
        guard isGreeted else {
            return Output(lines: [ControlReply.error(.badMessage, re: parsed.id)], close: true)
        }
        guard let target else { return Output(close: true) }
        return Output(lines: [reply(to: request, re: parsed.id, target: target)])
    }

    private func reply(to request: ControlRequest, re: Int?, target: ControlTarget) -> Data {
        let type = request.type
        func app(_ result: Result<ControlApp, ControlErrorCode>) -> Data {
            switch result {
            case .success(let a): return ControlReply.line(type: type, re: re, body: ControlReply.AppBody(app: a))
            case .failure(let code): return ControlReply.error(code, re: re)
            }
        }
        func output(_ result: Result<ControlOutput, ControlErrorCode>) -> Data {
            switch result {
            case .success(let o):
                return ControlReply.line(type: type, re: re, body: ControlReply.OutputBody(output: o))
            case .failure(let code): return ControlReply.error(code, re: re)
            }
        }
        switch request {
        case .hello:
            return ControlReply.error(.badMessage, re: re)     // handled in `handle`
        case .appsList:
            return ControlReply.line(type: type, re: re, body: ControlReply.AppsBody(apps: target.controlApps))
        case .devicesList:
            return ControlReply.line(type: type, re: re,
                                     body: ControlReply.DevicesBody(devices: target.controlDevices))
        case .outputGet:
            return output(.success(target.controlOutput))
        case .appSetVolume(let id, let volume):
            return app(target.setVolume(volume, appID: id))
        case .appSetMuted(let id, let muted):
            return app(target.setMuted(muted, appID: id))
        case .appSetOutput(let id, let uid):
            return app(target.setOutput(uid, appID: id))
        case .outputSetVolume(let volume):
            return output(target.setOutputVolume(volume))
        case .outputSetMuted(let muted):
            return output(target.setOutputMuted(muted))
        case .subscribe(let new):
            topics = new
            let sorted = new.sorted { $0.rawValue < $1.rawValue }
            return ControlReply.line(type: type, re: re, body: ControlReply.TopicsBody(topics: sorted))
        }
    }

    /// Event line for `topic` if this connection subscribed to it.
    func event(_ topic: ControlTopic, target: ControlTarget) -> Data? {
        guard isGreeted, topics.contains(topic) else { return nil }
        return ControlSession.eventLine(topic, target: target)
    }

    static func eventLine(_ topic: ControlTopic, target: ControlTarget) -> Data {
        switch topic {
        case .apps:
            return ControlReply.line(type: "apps.changed", re: nil, body: ControlReply.AppsBody(apps: target.controlApps))
        case .output:
            return ControlReply.line(type: "output.changed", re: nil,
                                     body: ControlReply.OutputBody(output: target.controlOutput))
        case .devices:
            return ControlReply.line(type: "devices.changed", re: nil,
                                     body: ControlReply.DevicesBody(devices: target.controlDevices))
        }
    }
}
