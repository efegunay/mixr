import CoreAudio
import Foundation
import Observation
import os

/// Mute of the system default input device, changed only through the control API for deckOS
/// push-to-talk and "microphones off" (deckOS docs/protocol.md 9.2 `input.*`). Follows the
/// default input and listens for mute changes made elsewhere. A push-to-talk hold (`InputHold`)
/// is muted again by a timer when its lease or the 60 s cap runs out, or when its connection
/// closes, so the microphone never stays open by accident (deckOS security.md 8, K7).
@MainActor
@Observable
final class InputMuteController {
    private(set) var deviceName: String?
    private(set) var isMuted = false
    private(set) var canMute = false
    private(set) var isHeld = false

    @ObservationIgnored private var device = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var inputHold = InputHold()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "InputMute")

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Re-reads the default input device and its mute. Moves the listener when the device changed.
    func refresh() {
        let current = (try? AudioObjectID.defaultInputDevice()) ?? AudioObjectID(kAudioObjectUnknown)
        if current != device {
            removeListener()
            device = current
            addListener()
        }
        readValues()
    }

    /// An absolute mute or unmute; ends any push-to-talk hold.
    func setMuted(_ muted: Bool) -> Bool {
        inputHold.release()
        return apply(muted: muted)
    }

    /// Push-to-talk: unmute for `lease` seconds on behalf of `owner`; renewed by calling again.
    func hold(owner: Int, lease: Double) -> Bool {
        refresh()
        guard canMute else { return false }
        switch inputHold.hold(owner: owner, lease: lease, now: Self.now) {
        case .unmute: if !apply(muted: false) { return false }
        case .mute: _ = apply(muted: true)
        case .none: break
        }
        schedule()
        return true
    }

    /// The connection `owner` closed: its hold ends and the microphone is muted.
    func closed(owner: Int) {
        if inputHold.closed(owner: owner) == .mute { _ = apply(muted: true) }
        schedule()
    }

    private func tick() {
        if inputHold.tick(now: Self.now) == .mute { _ = apply(muted: true) }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        if isHeld != inputHold.isActive { isHeld = inputHold.isActive }
        guard let deadline = inputHold.deadline else { return }
        let t = Timer(timeInterval: max(0.05, deadline - Self.now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func apply(muted: Bool) -> Bool {
        refresh()
        guard device != kAudioObjectUnknown, canMute else { return false }
        do {
            try device.setInputMuted(muted)
        } catch {
            logger.error("\(String(describing: error), privacy: .public)")
            readValues()
            return false
        }
        readValues()
        return true
    }

    private func readValues() {
        let name = device == kAudioObjectUnknown ? nil : device.name
        let muted = device == kAudioObjectUnknown ? false : (device.inputIsMuted ?? false)
        let settable = device != kAudioObjectUnknown && device.hasSettableInputMute
        if deviceName != name { deviceName = name }
        if isMuted != muted { isMuted = muted }
        if canMute != settable { canMute = settable }
    }

    private func addListener() {
        guard device != kAudioObjectUnknown else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.readValues() }
        }
        for address in AudioObjectID.inputMuteAddresses {
            var address = address
            guard AudioObjectHasProperty(device, &address) else { continue }
            let status = AudioObjectAddPropertyListenerBlock(device, &address, .main, block)
            if status != noErr { logger.error("Input mute listener failed: \(status)") }
        }
        listener = block
    }

    private func removeListener() {
        guard let listener, device != kAudioObjectUnknown else { return }
        for address in AudioObjectID.inputMuteAddresses {
            var address = address
            guard AudioObjectHasProperty(device, &address) else { continue }
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        }
        self.listener = nil
    }
}
