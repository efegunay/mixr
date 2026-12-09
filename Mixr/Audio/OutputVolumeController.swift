import CoreAudio
import Observation
import os

/// Volume and mute of the current system default output device (e.g. AirPods), shown above the
/// per-app list. Follows the default device and listens for changes made elsewhere (volume keys,
/// Control Center); `refresh()` is also called when the menu opens and by the app's slow timer,
/// in case the device's listeners do not fire.
@MainActor
@Observable
final class OutputVolumeController {
    private(set) var deviceName: String?
    /// For the device symbol: headphones for Bluetooth outputs, a speaker otherwise.
    private(set) var isBluetooth = false
    /// 0...1; nil when there is no default output or it has no volume control.
    private(set) var volume: Float32?
    private(set) var isMuted = false
    private(set) var canSetVolume = false
    private(set) var canMute = false

    @ObservationIgnored private var device = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "OutputVolume")

    /// Re-reads the default output device and its volume. Moves the listeners when the device changed.
    func refresh() {
        let current = (try? AudioObjectID.defaultOutputDevice()) ?? AudioObjectID(kAudioObjectUnknown)
        if current != device {
            removeListeners()
            device = current
            addListeners()
        }
        readValues()
    }

    func setVolume(_ value: Float32) {
        guard device != kAudioObjectUnknown, canSetVolume else { return }
        do {
            try device.setOutputVolume(value)
            // Like the system Sound menu: moving the slider up unmutes.
            if isMuted, value > 0, canMute { try device.setOutputMuted(false) }
        } catch {
            logger.error("\(String(describing: error), privacy: .public)")
        }
        readValues()
    }

    func toggleMute() {
        guard device != kAudioObjectUnknown, canMute else { return }
        do {
            try device.setOutputMuted(!isMuted)
        } catch {
            logger.error("\(String(describing: error), privacy: .public)")
        }
        readValues()
    }

    private func readValues() {
        guard device != kAudioObjectUnknown else {
            update(name: nil, volume: nil, muted: false, canSetVolume: false, canMute: false)
            return
        }
        update(
            name: device.name,
            volume: device.outputVolume,
            muted: device.outputIsMuted ?? false,
            canSetVolume: device.hasSettableOutputVolume,
            canMute: device.hasSettableOutputMute
        )
    }

    /// Assigns only changed values, so observers are not woken every timer tick.
    private func update(name: String?, volume: Float32?, muted: Bool, canSetVolume: Bool, canMute: Bool) {
        if deviceName != name { deviceName = name }
        let bluetooth = device != kAudioObjectUnknown && device.isBluetoothDevice
        if isBluetooth != bluetooth { isBluetooth = bluetooth }
        if self.volume != volume { self.volume = volume }
        if isMuted != muted { isMuted = muted }
        if self.canSetVolume != canSetVolume { self.canSetVolume = canSetVolume }
        if self.canMute != canMute { self.canMute = canMute }
    }

    private func addListeners() {
        guard device != kAudioObjectUnknown else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.readValues() }
        }
        for address in AudioObjectID.outputVolumeAddresses {
            var address = address
            guard AudioObjectHasProperty(device, &address) else { continue }
            let status = AudioObjectAddPropertyListenerBlock(device, &address, .main, block)
            if status != noErr { logger.error("Volume listener failed: \(status)") }
        }
        listener = block
    }

    private func removeListeners() {
        guard let listener, device != kAudioObjectUnknown else { return }
        for address in AudioObjectID.outputVolumeAddresses {
            var address = address
            guard AudioObjectHasProperty(device, &address) else { continue }
            // Fails harmlessly if the device is already gone.
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, listener)
        }
        self.listener = nil
    }
}
