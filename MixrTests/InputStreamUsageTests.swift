import CoreAudio
import XCTest
@testable import Mixr

final class InputStreamUsageTests: XCTestCase {
    private func usage(_ streams: [Int], device: [Int], tap: Int = 2) -> [UInt32]? {
        ProcessTap.inputStreamUsage(aggregateStreamChannels: streams, deviceStreamChannels: device, tapChannels: tap)
    }

    func testDeviceWithoutInputsNeedsNoChange() {
        XCTAssertEqual(usage([2], device: []), [])
    }

    func testHeadsetMicrophoneIsTurnedOffAndTapKept() {
        XCTAssertEqual(usage([1, 2], device: [1]), [0, 1])
    }

    func testSeveralDeviceStreamsAndSplitTapStreams() {
        XCTAssertEqual(usage([2, 4, 1, 1], device: [2, 4]), [0, 0, 1, 1])
    }

    func testUnexpectedLayoutIsRefused() {
        XCTAssertNil(usage([1, 1], device: [1]))       // what follows the device streams is not 2 channels
        XCTAssertNil(usage([1], device: [1]))          // no tap stream at all
        XCTAssertNil(usage([1, 2], device: [1, 1, 1])) // fewer streams than the device has
        XCTAssertNil(usage([2, 1], device: [1]))       // tap first, then the microphone
    }

    /// With the microphone stream turned off the IOProc gets a NULL buffer for it; the tap
    /// (the last channels) must still be played and the microphone never reach the output.
    func testRendererSkipsDisabledMicrophoneBuffer() {
        let frames = 4
        let input = AudioBufferList.allocate(maximumBuffers: 2)
        let tapData = UnsafeMutablePointer<Float32>.allocate(capacity: frames * 2)
        tapData.initialize(repeating: 0.5, count: frames * 2)
        input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: nil)
        input[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 2 * 4), mData: tapData)
        let output = AudioBufferList.allocate(maximumBuffers: 1)
        let outData = UnsafeMutablePointer<Float32>.allocate(capacity: frames * 2)
        outData.initialize(repeating: 9, count: frames * 2)
        output[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 2 * 4), mData: outData)
        defer {
            tapData.deallocate(); outData.deallocate()
            input.unsafeMutablePointer.deallocate(); output.unsafeMutablePointer.deallocate()
        }

        GainRenderer.render(input: input.unsafePointer, output: output.unsafeMutablePointer, tapChannels: 2, gain: GainBox(gain: 1))
        for index in 0..<(frames * 2) { XCTAssertEqual(outData[index], 0.5, accuracy: 1e-6) }
    }
}
