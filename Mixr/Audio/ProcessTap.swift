import CoreAudio
import Foundation
import os

/// Gain shared between the main thread (writer) and the real-time IO thread (reader).
///
/// A single aligned 32-bit float: loads and stores are not torn on arm64 or x86_64, and the IO
/// thread only needs some recent value, so no lock is used (locks are not allowed on the IO
/// thread). The ramp state is touched only by the IO thread.
final class GainBox: @unchecked Sendable {
    let target: UnsafeMutablePointer<Float32>
    let current: UnsafeMutablePointer<Float32>
    /// Incremented by the IO thread only; read on the main thread for logging.
    let shortBuffers: UnsafeMutablePointer<Int>

    init(gain: Float32) {
        shortBuffers = .allocate(capacity: 1)
        shortBuffers.initialize(to: 0)
        target = .allocate(capacity: 1)
        target.initialize(to: gain)
        current = .allocate(capacity: 1)
        current.initialize(to: gain)
    }

    deinit {
        target.deallocate()
        current.deallocate()
        shortBuffers.deallocate()
    }
}

/// One app's audio routed through a process tap: the tapped app is muted at the system level
/// (`CATapMuteBehavior.mutedWhenTapped`) while Mixr reads the tap in a private aggregate device
/// and plays it to the output device with a gain.
///
/// Built from the SDK 27.2 headers: `AudioHardwareTapping.h` (create/destroy tap),
/// `CATapDescription.h` (description, mute behavior), `AudioHardware.h` (aggregate keys,
/// sub-tap keys, `kAudioTapPropertyFormat`, `AudioDeviceCreateIOProcIDWithBlock`).
/// Resources are created in order tap → aggregate → IOProc and destroyed in reverse.
@MainActor
final class ProcessTap {
    let processObjectIDs: [AudioObjectID]
    private let gain: GainBox
    private let logger = Logger(subsystem: "dev.efegunay.Mixr", category: "ProcessTap")

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var isRunning = false

    /// Output device UID chosen for this app; nil follows the system default output.
    let outputUID: String?
    /// UID of the device the aggregate actually plays to, set once started.
    private(set) var playingToUID: String?

    static let aggregateUIDPrefix = "dev.efegunay.Mixr."

    init(processObjectIDs: [AudioObjectID], outputUID: String?, gain: Float32) {
        self.processObjectIDs = processObjectIDs
        self.outputUID = outputUID
        self.gain = GainBox(gain: gain)
    }

    /// Takes effect within one IO buffer, ramped over that buffer to avoid clicks.
    func setGain(_ value: Float32) {
        gain.target.pointee = max(0, value)
    }

    func start(name: String) throws {
        guard !isRunning else { return }
        do {
            try createTap(name: name)
            try createAggregate(name: name)
            try startIO()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let ioProcID {
            if isRunning { AudioDeviceStop(aggregateID, ioProcID) }
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        isRunning = false
        if aggregateID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyAggregateDevice(aggregateID)
            if status != noErr { logger.error("Destroy aggregate failed: \(status)") }
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            let status = AudioHardwareDestroyProcessTap(tapID)
            if status != noErr { logger.error("Destroy tap failed: \(status)") }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - Setup

    private var tapUUID = UUID()
    private var tapChannelCount = 2
    private(set) var tapSampleRate: Float64 = 0
    /// Whether the sub-tap was created with drift compensation.
    private(set) var driftCompensation = false

    private func createTap(name: String) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = tapUUID
        description.name = "Mixr \(name)"
        description.isPrivate = true
        // Silent at the speakers only while Mixr reads the tap; normal audio returns if Mixr stops.
        description.muteBehavior = .mutedWhenTapped

        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &id)
        guard status == noErr else { throw CoreAudioError(status: status, operation: "AudioHardwareCreateProcessTap") }
        tapID = id

        if let format = try? id.tapFormat() {
            tapChannelCount = max(1, Int(format.mChannelsPerFrame))
            tapSampleRate = format.mSampleRate
            logger.info("Tap format: \(format.mSampleRate) Hz, \(format.mChannelsPerFrame) ch, flags \(format.mFormatFlags)")
        }
    }

    private func createAggregate(name: String) throws {
        let output: AudioObjectID
        if let outputUID {
            guard let device = AudioObjectID.device(withUID: outputUID) else {
                throw CoreAudioError(status: kAudioHardwareBadDeviceError, operation: "Finding output device \(outputUID)")
            }
            output = device
        } else {
            output = try AudioObjectID.defaultOutputDevice()
        }
        let outputUID = try output.deviceUID()
        playingToUID = outputUID
        let defaultUID = (try? AudioObjectID.defaultOutputDevice()).flatMap { try? $0.deviceUID() }

        // The aggregate runs on the output device's clock and rate; the tap follows the device
        // the app plays to (the system default). Sub-tap drift compensation keeps the two in
        // step. ASSUMPTION, not stated in AudioHardware.h: it also resamples when the nominal
        // rates differ (e.g. 48 kHz tap to a 44.1 kHz output). The HAL gives the tap the same
        // frame count as the output either way, so only listening can confirm it: a wrong
        // assumption sounds ~8% slow and low, or crackles. (`GainBox.shortBuffers` only catches
        // partial deliveries, not this.) Compensation is off only when the output is the default
        // Bluetooth device at the same rate: tap and output then share one clock and
        // compensation only adds periodic sample insert/drop (crackle, per FineTune).
        let tapRate = tapSampleRate
        let outputRate = output.nominalSampleRate ?? 0
        let tapDrift = Self.needsTapDriftCompensation(
            tapRate: tapRate, outputRate: outputRate,
            outputIsBluetooth: output.isBluetoothDevice, outputIsDefault: outputUID == defaultUID
        )
        driftCompensation = tapDrift
        logger.notice("Routing \(name, privacy: .public) to \(output.name ?? outputUID, privacy: .public): tap \(tapRate) Hz, output \(outputRate) Hz, drift compensation \(tapDrift)")

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mixr \(name)",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tapUUID.uuidString, kAudioSubTapDriftCompensationKey: tapDrift ? 1 : 0],
            ],
        ]

        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        guard status == noErr else { throw CoreAudioError(status: status, operation: "AudioHardwareCreateAggregateDevice") }
        aggregateID = id
        if output.inputStreamCount > 0 {
            logger.notice("Output device has input streams; assuming the tap's channels come last in the aggregate input")
        }
    }

    /// Unknown rates (0) count as equal.
    nonisolated static func needsTapDriftCompensation(
        tapRate: Float64, outputRate: Float64, outputIsBluetooth: Bool, outputIsDefault: Bool
    ) -> Bool {
        let ratesDiffer = tapRate > 0 && outputRate > 0 && abs(tapRate - outputRate) > 0.5
        return ratesDiffer || !outputIsBluetooth || !outputIsDefault
    }

    /// IO cycles so far in which the tap delivered fewer frames than the output needed.
    var shortBufferCount: Int { gain.shortBuffers.pointee }

    private func startIO() throws {
        // nil queue: the HAL calls the block directly on its real-time IO thread.
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(
            &procID, aggregateID, nil, GainRenderer.makeIOBlock(tapChannels: tapChannelCount, gain: gain)
        )
        guard status == noErr, let procID else { throw CoreAudioError(status: status, operation: "AudioDeviceCreateIOProcIDWithBlock") }
        ioProcID = procID

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw CoreAudioError(status: status, operation: "AudioDeviceStart") }
    }
}

/// The IO-thread work. No allocation, locks, logging, async or Objective-C here.
enum GainRenderer {
    /// Built in this non-isolated type so the block carries no main-actor isolation.
    static func makeIOBlock(tapChannels: Int, gain: GainBox) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in
            render(input: input, output: output, tapChannels: tapChannels, gain: gain)
        }
    }

    static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        tapChannels: Int,
        gain: GainBox
    ) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)

        // Total input channels; the tap's channels are the last `tapChannels` of them.
        var inputChannelTotal = 0
        for buffer in inputs { inputChannelTotal += Int(buffer.mNumberChannels) }
        let firstTapChannel = max(0, inputChannelTotal - tapChannels)
        let usableTapChannels = inputChannelTotal - firstTapChannel

        var short = false
        let start = gain.current.pointee
        let end = gain.target.pointee
        gain.current.pointee = end

        var outputChannelBase = 0
        for outBuffer in outputs {
            guard let outData = outBuffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let outChannels = Int(outBuffer.mNumberChannels)
            guard outChannels > 0 else { continue }
            let frames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float32>.size * outChannels)

            for outChannel in 0..<outChannels {
                let globalOut = outputChannelBase + outChannel
                // Map output channel n to tap channel n; mono tap feeds every channel; extra
                // output channels (surround) stay silent.
                let tapChannel: Int
                if usableTapChannels == 1 {
                    tapChannel = 0
                } else if globalOut < usableTapChannels {
                    tapChannel = globalOut
                } else {
                    zero(outData, channel: outChannel, of: outChannels, frames: frames)
                    continue
                }
                guard let source = locate(channel: firstTapChannel + tapChannel, in: inputs) else {
                    zero(outData, channel: outChannel, of: outChannels, frames: frames)
                    continue
                }
                let count = min(frames, source.frames)
                if source.frames < frames { short = true }
                let step = count > 0 ? (end - start) / Float32(count) : 0
                var g = start
                for frame in 0..<count {
                    outData[frame * outChannels + outChannel] = source.data[frame * source.stride + source.offset] * g
                    g += step
                }
                for frame in count..<frames {
                    outData[frame * outChannels + outChannel] = 0
                }
            }
            outputChannelBase += outChannels
        }
        if short { gain.shortBuffers.pointee &+= 1 }
    }

    private struct Source {
        let data: UnsafeMutablePointer<Float32>
        let offset: Int
        let stride: Int
        let frames: Int
    }

    /// Finds input channel `index` across the (interleaved or not) input buffers.
    private static func locate(channel index: Int, in buffers: UnsafeMutableAudioBufferListPointer) -> Source? {
        var base = 0
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            if index < base + channels {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float32.self), channels > 0 else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
                return Source(data: data, offset: index - base, stride: channels, frames: frames)
            }
            base += channels
        }
        return nil
    }

    private static func zero(_ data: UnsafeMutablePointer<Float32>, channel: Int, of channels: Int, frames: Int) {
        for frame in 0..<frames { data[frame * channels + channel] = 0 }
    }
}
