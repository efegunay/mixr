import CoreAudio

/// Mute of the system default input device (the microphone in the Sound settings), for
/// push-to-talk from deckOS (deckOS docs/protocol.md 9.2 `input.*`). Uses
/// `kAudioDevicePropertyMute` (AudioHardware.h, UInt32 0/1) on the input scope, main element.
/// Devices without a settable input mute (some USB microphones) are reported, not worked around.
extension AudioObjectID {
    private static let inputMuteAddress = AudioObjectID.address(
        kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeInput
    )

    static var inputMuteAddresses: [AudioObjectPropertyAddress] { [inputMuteAddress] }

    static func defaultInputDevice() throws -> AudioObjectID {
        let id = try AudioObjectID.system.read(kAudioHardwarePropertyDefaultInputDevice,
                                               default: AudioObjectID(kAudioObjectUnknown))
        guard id != kAudioObjectUnknown else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "default input device")
        }
        return id
    }

    var hasSettableInputMute: Bool {
        var address = Self.inputMuteAddress
        guard AudioObjectHasProperty(self, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(self, &address, &settable) == noErr && settable.boolValue
    }

    var inputIsMuted: Bool? {
        var address = Self.inputMuteAddress
        guard AudioObjectHasProperty(self, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        return status == noErr ? value != 0 : nil
    }

    func setInputMuted(_ muted: Bool) throws {
        var address = Self.inputMuteAddress
        var value: UInt32 = muted ? 1 : 0
        let status = AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "set input mute")
        }
    }
}
