import CoreAudio
import XCTest
@testable import Mixr

final class ShortBufferTests: XCTestCase {
    private func list(channels: Int, frames: Int) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        let data = UnsafeMutablePointer<Float32>.allocate(capacity: frames * channels)
        data.initialize(repeating: 1, count: frames * channels)
        list[0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: data)
        return list
    }

    func testShortTapInputIsCountedOncePerCycle() {
        let input = list(channels: 2, frames: 3)
        let output = list(channels: 2, frames: 4)
        defer {
            for l in [input, output] { l[0].mData?.deallocate(); l.unsafeMutablePointer.deallocate() }
        }
        let gain = GainBox(gain: 1)

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)
        XCTAssertEqual(gain.shortBuffers.pointee, 1)
        let out = output[0].mData!.assumingMemoryBound(to: Float32.self)
        XCTAssertEqual(out[3 * 2], 0) // missing frame is silent
    }

    func testFullInputIsNotCounted() {
        let input = list(channels: 2, frames: 4)
        let output = list(channels: 2, frames: 4)
        defer {
            for l in [input, output] { l[0].mData?.deallocate(); l.unsafeMutablePointer.deallocate() }
        }
        let gain = GainBox(gain: 1)
        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: gain)
        XCTAssertEqual(gain.shortBuffers.pointee, 0)
    }
}
