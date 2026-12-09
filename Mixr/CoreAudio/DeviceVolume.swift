import AudioToolbox
import CoreAudio

/// Volume and mute of an output device as a whole (what the system Sound menu changes).
///
/// Volume uses `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` (AudioToolbox,
/// AudioHardwareService.h): a 0...1 Float32 that drives the device's main volume control, or its
/// preferred stereo/multichannel channel controls while keeping their balance. The old
/// `AudioHardwareService*` functions are deprecated; the selector is read and written with the
/// plain `AudioObject*PropertyData` calls. Mute is `kAudioDevicePropertyMute` (AudioHardware.h,
/// UInt32 0/1) on the output scope, main element.
extension AudioObjectID {
    private static let mainVolumeAddress = AudioObjectID.address(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput
    )
    private static let muteAddress = AudioObjectID.address(
        kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput
    )

    static var outputVolumeAddresses: [AudioObjectPropertyAddress] { [mainVolumeAddress, muteAddress] }

    var hasSettableOutputVolume: Bool { isSettable(Self.mainVolumeAddress) }
    var hasSettableOutputMute: Bool { isSettable(Self.muteAddress) }

    /// 0...1, or nil when the device has no volume control (many HDMI/DisplayPort outputs).
    var outputVolume: Float32? {
        var address = Self.mainVolumeAddress
        guard AudioObjectHasProperty(self, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        return status == noErr && value.isFinite ? Swift.min(1, Swift.max(0, value)) : nil
    }

    var outputIsMuted: Bool? {
        var address = Self.muteAddress
        guard AudioObjectHasProperty(self, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        return status == noErr ? value != 0 : nil
    }

    func setOutputVolume(_ volume: Float32) throws {
        var address = Self.mainVolumeAddress
        var value = Swift.min(1, Swift.max(0, volume.isFinite ? volume : 1))
        let status = AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "set output volume")
        }
    }

    func setOutputMuted(_ muted: Bool) throws {
        var address = Self.muteAddress
        var value: UInt32 = muted ? 1 : 0
        let status = AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "set output mute")
        }
    }

    private func isSettable(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        guard AudioObjectHasProperty(self, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(self, &address, &settable) == noErr && settable.boolValue
    }
}

/// Changing the system output device, like picking one in the Sound menu.
extension AudioObjectID {
    /// Writes `kAudioHardwarePropertyDefaultOutputDevice` (AudioHardware.h) on the system object.
    static func setDefaultOutputDevice(_ device: AudioObjectID) throws {
        var address = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = device
        let status = AudioObjectSetPropertyData(
            AudioObjectID.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value
        )
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "set default output device")
        }
    }
}
