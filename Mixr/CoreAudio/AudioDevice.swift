import CoreAudio
import Foundation

/// Output device lookups used to build a tap's aggregate device.
extension AudioObjectID {
    /// `kAudioHardwarePropertyDefaultOutputDevice` on the system object.
    static func defaultOutputDevice() throws -> AudioObjectID {
        let id = try AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
        guard id != kAudioObjectUnknown else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "default output device")
        }
        return id
    }

    /// `kAudioDevicePropertyDeviceUID` (CFString, caller releases).
    func deviceUID() throws -> String {
        guard let uid = try readString(kAudioDevicePropertyDeviceUID) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "device UID")
        }
        return uid
    }

    var isBluetoothDevice: Bool {
        let transport = (try? read(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    var isAggregateDevice: Bool {
        ((try? read(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0) == kAudioDeviceTransportTypeAggregate
    }

    /// Number of input streams (e.g. a headset microphone) the device has.
    var inputStreamCount: Int {
        var address = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    /// `kAudioDevicePropertyStreamConfiguration` (input scope): channels of each input stream, in
    /// stream order (one AudioBuffer per stream).
    func inputStreamChannelCounts() throws -> [Int] {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size)
        guard status == noErr else { throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyDataSize('slay')") }
        guard size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, raw)
        guard status == noErr else { throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyData('slay')") }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    /// `kAudioTapPropertyFormat`: the format of the tap's audio inside an aggregate device.
    func tapFormat() throws -> AudioStreamBasicDescription {
        try read(kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
    }
}

extension AudioObjectID {
    /// `kAudioHardwarePropertyDevices`: every audio device on the system.
    static func allDevices() throws -> [AudioObjectID] {
        try AudioObjectID.system.readArray(kAudioHardwarePropertyDevices, element: AudioObjectID(kAudioObjectUnknown))
    }

    /// `kAudioObjectPropertyName` (CFString, caller releases).
    var name: String? { try? readString(kAudioObjectPropertyName) }

    /// Number of output streams; zero for input-only devices.
    var outputStreamCount: Int {
        var address = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    /// `kAudioDevicePropertyNominalSampleRate` (Float64).
    var nominalSampleRate: Float64? { try? read(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) }

    /// `kAudioHardwarePropertyTranslateUIDToDevice`: the device with this UID, or nil if it is gone.
    static func device(withUID uid: String) -> AudioObjectID? {
        var address = AudioObjectID.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID.system, &address, UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device
            )
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }
}
