import CoreAudio
import XCTest
@testable import Mixr

final class GainRendererTests: XCTestCase {
    /// Builds an AudioBufferList with one buffer per entry of `channelsPerBuffer`.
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

    private func sample(_ list: UnsafeMutableAudioBufferListPointer, buffer: Int, channel: Int, frame: Int) -> Float32 {
        let channels = Int(list[buffer].mNumberChannels)
        return list[buffer].mData!.assumingMemoryBound(to: Float32.self)[frame * channels + channel]
    }

    func testSteadyGainScalesStereoInterleaved() {
        let input = makeList(channelsPerBuffer: [2], frames: 4) { channel, frame in Float32(channel + 1) * 0.1 * Float32(frame + 1) }
        let output = makeList(channelsPerBuffer: [2], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }
        let gain = GainBox(gain: 0.5)

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)

        for frame in 0..<4 {
            XCTAssertEqual(sample(output, buffer: 0, channel: 0, frame: frame), 0.05 * Float32(frame + 1), accuracy: 1e-6)
            XCTAssertEqual(sample(output, buffer: 0, channel: 1, frame: frame), 0.1 * Float32(frame + 1), accuracy: 1e-6)
        }
    }

    func testMuteWritesSilence() {
        let input = makeList(channelsPerBuffer: [2], frames: 8) { _, _ in 0.7 }
        let output = makeList(channelsPerBuffer: [2], frames: 8) { _, _ in 9 }
        defer { free(input); free(output) }
        let gain = GainBox(gain: 0)

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)

        for frame in 0..<8 {
            XCTAssertEqual(sample(output, buffer: 0, channel: 0, frame: frame), 0)
            XCTAssertEqual(sample(output, buffer: 0, channel: 1, frame: frame), 0)
        }
    }

    func testTapChannelsAreTakenAfterDeviceInputChannels() {
        // Buffer 0: a mono microphone of the output device (value 5). Buffer 1: the stereo tap.
        let input = makeList(channelsPerBuffer: [1, 2], frames: 2) { channel, _ in channel == 0 ? 5 : Float32(channel) }
        let output = makeList(channelsPerBuffer: [1, 1], frames: 2) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 1))

        XCTAssertEqual(sample(output, buffer: 0, channel: 0, frame: 1), 1)
        XCTAssertEqual(sample(output, buffer: 1, channel: 0, frame: 1), 2)
    }

    func testExtraOutputChannelsAreSilent() {
        let input = makeList(channelsPerBuffer: [2], frames: 2) { _, _ in 0.5 }
        let output = makeList(channelsPerBuffer: [4], frames: 2) { _, _ in 9 }
        defer { free(input); free(output) }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 1))

        XCTAssertEqual(sample(output, buffer: 0, channel: 1, frame: 0), 0.5)
        XCTAssertEqual(sample(output, buffer: 0, channel: 2, frame: 0), 0)
        XCTAssertEqual(sample(output, buffer: 0, channel: 3, frame: 1), 0)
    }

    func testGainChangeRampsAcrossOneBuffer() {
        let input = makeList(channelsPerBuffer: [2], frames: 4) { _, _ in 1 }
        let output = makeList(channelsPerBuffer: [2], frames: 4) { _, _ in 9 }
        defer { free(input); free(output) }
        let gain = GainBox(gain: 1)
        gain.target.pointee = 0

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)

        XCTAssertEqual(sample(output, buffer: 0, channel: 0, frame: 0), 1, accuracy: 1e-6)
        XCTAssertEqual(sample(output, buffer: 0, channel: 0, frame: 3), 0.25, accuracy: 1e-6)
        XCTAssertEqual(gain.current.pointee, 0)
    }
}
