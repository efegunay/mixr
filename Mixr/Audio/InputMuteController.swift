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
    /// The device a hold unmuted; it is the one muted again, even if the default input changed.
    @ObservationIgnored private var heldDevice = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "InputMute")

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Re-reads the default input device and its mute. Moves the listener when the device changed.
    /// A hold on the previous default ends: that microphone is muted again at once (K7), and
    /// later renewals of that press do not open the new default (deckOS review B2).
    func refresh() {
        let current = (try? AudioObjectID.defaultInputDevice()) ?? AudioObjectID(kAudioObjectUnknown)
        if current != device {
            removeListener()
            device = current
            addListener()
            if inputHold.isActive, heldDevice != current {
                inputHold.revoke()
                muteHeldDevice()
                schedule()
            }
        }
        readValues()
    }

    /// An absolute mute or unmute from control connection `sender` (nil: Mixr itself); ends any
    /// push-to-talk hold, and a hold it ends for another press stays ended (deckOS review B2).
    func setMuted(_ muted: Bool, sender: Int? = nil) -> Bool {
        let wasHeld = inputHold.isActive
        inputHold.release(by: sender)
        if wasHeld, muted { muteHeldDevice() }
        heldDevice = AudioObjectID(kAudioObjectUnknown)
        schedule()
        return apply(muted: muted)
    }

    /// Push-to-talk: unmute for `lease` seconds on behalf of `owner`; renewed by calling again
    /// with the same `holdID`. A renewal of a press that already ended changes nothing.
    func hold(owner: Int, holdID: Int? = nil, lease: Double) -> Bool {
        refresh()
        guard canMute else { return false }
        let wasActive = inputHold.isActive
        switch inputHold.hold(owner: owner, holdID: holdID, lease: lease, now: Self.now) {
        case .unmute:
            if !wasActive || heldDevice != device {
                guard apply(muted: false) else {
                    // Nothing was opened: no hold to keep.
                    inputHold.release()
                    schedule()
                    return false
                }
                heldDevice = device
            }
        case .mute, .none:
            break
        }
        schedule()
        return true
    }

    /// The connection `owner` closed: its hold ends and the microphone is muted.
    func closed(owner: Int) {
        if inputHold.closed(owner: owner) == .mute { muteHeldDevice() }
        schedule()
    }

    /// After sleep the lease clock stood still: a hold that was open is ended at wake, and a key
    /// still down from before the sleep does not reopen it (deckOS review B2).
    func didWake() {
        guard inputHold.isActive else { return }
        inputHold.revoke()
        muteHeldDevice()
        schedule()
    }

    private func tick() {
        if inputHold.tick(now: Self.now) == .mute { muteHeldDevice() }
        schedule()
    }

    /// Mutes the device the hold unmuted, which may no longer be the default input.
    private func muteHeldDevice() {
        let target = heldDevice
        heldDevice = AudioObjectID(kAudioObjectUnknown)
        guard target != kAudioObjectUnknown else { return }
        do {
            try target.setInputMuted(true)
        } catch {
            logger.error("\(String(describing: error), privacy: .public)")
        }
        readValues()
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
