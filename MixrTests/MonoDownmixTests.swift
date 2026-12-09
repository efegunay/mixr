import CoreAudio
import XCTest
@testable import Mixr

/// A stereo tap played to a one-channel output must keep both channels (Codex review 3.3).
final class MonoDownmixTests: XCTestCase {
    private func makeList(channelsPerBuffer: [Int], frames: Int, fill: (Int, Int) -> Float32) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: channelsPerBuffer.count)
        var globalChannel = 0
        for (index, channels) in channelsPerBuffer.enumerated() {
            let data = UnsafeMutablePointer<Float32>.allocate(capacity: frames * channels)
            for frame in 0..<frames {
                for channel in 0..<channels {
                    data[frame * channels + channel] = fill(globalChannel + channel, frame)
                }
            }
            list[index] = AudioBuffer(
                mNumberChannels: UInt32(channels),
                mDataByteSize: UInt32(frames * channels * MemoryLayout<Float32>.size),
                mData: UnsafeMutableRawPointer(data)
            )
            globalChannel += channels
        }
        return list
    }

    private func free(_ list: UnsafeMutableAudioBufferListPointer) {
        for buffer in list { buffer.mData?.deallocate() }
        list.unsafeMutablePointer.deallocate()
    }

    private func monoSamples(_ list: UnsafeMutableAudioBufferListPointer, frames: Int) -> [Float32] {
        let data = list[0].mData!.assumingMemoryBound(to: Float32.self)
        return (0..<frames).map { data[$0] }
    }

    func testRightOnlyStereoIsAudibleOnMonoOutput() {
        // Left silent, right full scale: before the fix the mono output was all zeros.
        let input = makeList(channelsPerBuffer: [2], frames: 4) { channel, _ in channel == 0 ? 0 : 1 }
        let output = makeList(channelsPerBuffer: [1], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 1))

        for value in monoSamples(output, frames: 4) { XCTAssertEqual(value, 0.5, accuracy: 1e-6) }
    }

    func testBothChannelsAreAveragedWithGain() {
        let input = makeList(channelsPerBuffer: [2], frames: 3) { channel, _ in channel == 0 ? 0.4 : 0.6 }
        let output = makeList(channelsPerBuffer: [1], frames: 3) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 0.5))

        for value in monoSamples(output, frames: 3) { XCTAssertEqual(value, 0.25, accuracy: 1e-6) }
    }

    func testMuteIsSilentOnMonoOutput() {
        let input = makeList(channelsPerBuffer: [2], frames: 4) { _, _ in 0.9 }
        let output = makeList(channelsPerBuffer: [1], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 0))

        XCTAssertEqual(monoSamples(output, frames: 4), [0, 0, 0, 0])
    }

    func testRampAppliesToTheDownmix() {
        let input = makeList(channelsPerBuffer: [2], frames: 4) { _, _ in 1 }
        let output = makeList(channelsPerBuffer: [1], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }
        let gain = GainBox(gain: 1)
        gain.storeTarget(0)

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)

        let samples = monoSamples(output, frames: 4)
        XCTAssertEqual(samples[0], 1, accuracy: 1e-6)
        XCTAssertEqual(samples[3], 0.25, accuracy: 1e-6)
        XCTAssertEqual(gain.current.pointee, 0)
    }

    func testTapAfterDeviceMicrophoneIsDownmixedWithoutTheMicrophone() {
        // Buffer 0: the output device's mono microphone (value 5), then the stereo tap.
        let input = makeList(channelsPerBuffer: [1, 2], frames: 2) { channel, _ in channel == 0 ? 5 : 1 }
        let output = makeList(channelsPerBuffer: [1], frames: 2) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 1))

        for value in monoSamples(output, frames: 2) { XCTAssertEqual(value, 1, accuracy: 1e-6) }
    }

    func testShortStereoInputOnMonoOutputIsCountedAndPadded() {
        let input = makeList(channelsPerBuffer: [2], frames: 3) { _, _ in 1 }
        let output = makeList(channelsPerBuffer: [1], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }
        let gain = GainBox(gain: 1)

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)

        XCTAssertEqual(gain.loadShortBuffers(), 1)
        XCTAssertEqual(monoSamples(output, frames: 4)[3], 0)
    }

    func testMonoTapOnMonoOutputIsUnchanged() {
        let input = makeList(channelsPerBuffer: [1], frames: 2) { _, _ in 0.7 }
        let output = makeList(channelsPerBuffer: [1], frames: 2) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 1, gain: GainBox(gain: 1))

        for value in monoSamples(output, frames: 2) { XCTAssertEqual(value, 0.7, accuracy: 1e-6) }
    }
}
