import CoreAudio
import Foundation

/// An OSStatus returned by a Core Audio call, with the call that failed.
struct CoreAudioError: Error, CustomStringConvertible {
    let status: OSStatus
    let operation: String

    var description: String { "\(operation) failed with OSStatus \(status)" }
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Reads a fixed-size property value. `T` must be a plain value type (UInt32, pid_t, ...).
    func read<T>(_ selector: AudioObjectPropertySelector, default value: T) throws -> T {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var result = value
        let status = withUnsafeMutableBytes(of: &result) { buffer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyData(\(selector.fourCC))")
        }
        return result
    }

    /// Reads a property whose value is an array of fixed-size elements.
    func readArray<T>(_ selector: AudioObjectPropertySelector, element: T) throws -> [T] {
        var address = Self.address(selector)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size)
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyDataSize(\(selector.fourCC))")
        }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        var values = [T](repeating: element, count: count)
        status = values.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyData(\(selector.fourCC))")
        }
        return Array(values.prefix(Int(size) / MemoryLayout<T>.stride))
    }

    /// Reads a CFString property. AudioHardware.h says the caller releases the returned string,
    /// so the value is taken as retained.
    func readString(_ selector: AudioObjectPropertySelector) throws -> String? {
        var address = Self.address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value)
        guard status == noErr else {
            throw CoreAudioError(status: status, operation: "AudioObjectGetPropertyData(\(selector.fourCC))")
        }
        return value?.takeRetainedValue() as String?
    }
}

// MARK: - Process objects (AudioHardware.h, "Process Properties")

extension AudioObjectID {
    /// `kAudioHardwarePropertyProcessObjectList`: every client process connected to the HAL.
    static func readProcessObjectList() throws -> [AudioObjectID] {
        try AudioObjectID.system.readArray(kAudioHardwarePropertyProcessObjectList, element: AudioObjectID(kAudioObjectUnknown))
    }

    var processPID: pid_t? { try? read(kAudioProcessPropertyPID, default: pid_t(0)) }

    var processBundleID: String? {
        guard let id = try? readString(kAudioProcessPropertyBundleID), !id.isEmpty else { return nil }
        return id
    }

    /// `kAudioProcessPropertyIsRunningOutput`: 1 while the process runs IO with an active output stream.
    var processIsRunningOutput: Bool {
        ((try? read(kAudioProcessPropertyIsRunningOutput, default: UInt32(0))) ?? 0) != 0
    }
}

extension UInt32 {
    /// Four-character code, for log and error messages.
    var fourCC: String {
        let bytes = [24, 16, 8, 0].map { UInt8((self >> $0) & 0xFF) }
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return "'" + String(decoding: bytes, as: UTF8.self) + "'"
        }
        return String(self)
    }
}
