import AppKit
import Observation
import os

enum AudioCapturePermissionState: Equatable {
    /// The user has not answered the system prompt yet.
    case notDetermined
    case denied
    case granted
    /// macOS gave no answer we can read (see `TCCBridge`).
    case unknown

    /// Whether Mixr may tap apps. Without the permission a tap delivers no audio while the app is
    /// still muted at the speakers, so taps are only made when access is granted or cannot be read.
    var allowsTaps: Bool { self == .granted || self == .unknown }

    /// Whether saved settings may be applied on their own (at launch, when an app starts
    /// playing). Only with a confirmed grant: when the state cannot be read, the permission may
    /// be denied, and a tap would then silence the app. The user can still change apps by hand.
    var restoresSavedSettings: Bool { self == .granted }
}

/// Tracks the "System Audio Recording" permission that process taps need
/// (`NSAudioCaptureUsageDescription` in Info.plist).
///
/// macOS has no public API to read or request this permission. Apple's sample
/// ("Capturing system audio with Core Audio taps") only says the prompt appears the first time
/// an aggregate device with a tap starts. To show a clear state before that, this uses the
/// private TCC calls through `TCCBridge`; if they are missing, the state is `.unknown` and the
/// UI points the user to System Settings.
@MainActor
@Observable
final class AudioCapturePermission {
    private(set) var state: AudioCapturePermissionState = .unknown
    private(set) var isRequesting = false

    /// Called on the main thread after `state` changes.
    @ObservationIgnored var onStateChange: ((AudioCapturePermissionState) -> Void)?

    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "Permission")
    @ObservationIgnored private var ticks = 0

    init() {
        refresh()
        // A menu bar app is rarely "activated", and the user changes this setting in System
        // Settings, so poll cheaply: every 2 s until granted, then every 10 s so that turning
        // access off later releases the taps.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                self.ticks &+= 1
                if self.state != .granted || self.ticks % 5 == 0 { self.refresh() }
            }
        }
    }

    func refresh() {
        let newState = TCCBridge.preflightAudioCapture()
        // The request callback may never come if the prompt is not shown; any answered state ends it.
        if newState != .notDetermined { isRequesting = false }
        setState(newState)
    }

    private func setState(_ newState: AudioCapturePermissionState) {
        guard newState != state else { return }
        logger.notice("Audio capture permission: \(String(describing: newState), privacy: .public)")
        state = newState
        onStateChange?(newState)
    }

    /// Shows the system prompt. macOS only shows it while the state is `.notDetermined`.
    func request() {
        guard !isRequesting else { return }
        guard TCCBridge.isRequestAvailable else {
            openSystemSettings()
            return
        }
        isRequesting = true
        TCCBridge.requestAudioCapture { [weak self] granted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isRequesting = false
                    // No immediate re-read: TCC may still report "not determined" for a moment,
                    // which would tear the just-allowed taps down again. The timer re-reads it.
                    self.setState(granted ? .granted : .denied)
                }
            }
        }
    }

    /// Opens Privacy & Security in System Settings. The exact pane anchor for
    /// "Screen & System Audio Recording" is not documented, so this opens the parent pane.
    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Runtime lookup of the private TCC functions for the `kTCCServiceAudioCapture` service.
///
/// Not public API. Signatures as used by open-source tap apps (FineTune, AudioCap):
/// `int TCCAccessPreflight(CFStringRef service, CFDictionaryRef options)` returning
/// 0 = granted, 1 = denied, other = not asked yet; and
/// `void TCCAccessRequest(CFStringRef service, CFDictionaryRef options, void (^)(Bool granted))`.
/// Each is looked up with `dlsym` and skipped when missing, so a future macOS that removes them
/// degrades to `.unknown` instead of crashing.
enum TCCBridge {
    private static let service = "kTCCServiceAudioCapture" as CFString

    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias RequestFunction = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let handle: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private static let preflight: PreflightFunction? = {
        guard let handle, let symbol = dlsym(handle, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: PreflightFunction.self)
    }()

    private static let request: RequestFunction? = {
        guard let handle, let symbol = dlsym(handle, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(symbol, to: RequestFunction.self)
    }()

    static var isRequestAvailable: Bool { request != nil }

    static func preflightAudioCapture() -> AudioCapturePermissionState {
        guard let preflight else { return .unknown }
        switch preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notDetermined
        }
    }

    static func requestAudioCapture(completion: @escaping @Sendable (Bool) -> Void) {
        guard let request else {
            completion(false)
            return
        }
        request(service, nil) { granted in completion(granted) }
    }
}
