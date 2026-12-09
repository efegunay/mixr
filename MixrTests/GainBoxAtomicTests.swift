import XCTest
@testable import Mixr

/// The values shared with the IO thread go through atomic helpers (Codex review 3.1).
final class GainBoxAtomicTests: XCTestCase {
    func testTargetStoreAndLoad() {
        let gain = GainBox(gain: 1)
        gain.storeTarget(0.25)
        XCTAssertEqual(gain.loadTarget(), 0.25)
        XCTAssertEqual(gain.current.pointee, 1, "the ramp state only changes on render")
    }

    func testConcurrentShortBufferIncrementsAreNotLost() {
        let gain = GainBox(gain: 1)
        let threads = 8
        let perThread = 50_000
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            for _ in 0..<perThread { gain.countShortBuffer() }
        }
        XCTAssertEqual(gain.loadShortBuffers(), threads * perThread)
    }

    func testConcurrentTargetWritesAreReadWhole() {
        // Every value read while another thread writes must be one that was written.
        let gain = GainBox(gain: 0)
        let written: Set<Float32> = [0, 0.125, 0.5, 1]
        let values = Array(written)
        var unexpected = 0
        DispatchQueue.concurrentPerform(iterations: 2) { worker in
            if worker == 0 {
                for i in 0..<200_000 { gain.storeTarget(values[i % values.count]) }
            } else {
                var bad = 0
                for _ in 0..<200_000 where !written.contains(gain.loadTarget()) { bad += 1 }
                unexpected = bad
            }
        }
        XCTAssertEqual(unexpected, 0)
    }

    func testVolumeIsClampedToZeroThroughOne() {
        XCTAssertEqual(AppVolume.clampedVolume(-0.5), 0)
        XCTAssertEqual(AppVolume.clampedVolume(7), 1)
        XCTAssertEqual(AppVolume.clampedVolume(.nan), 1)
        XCTAssertEqual(AppVolume.clampedVolume(.infinity), 1)
        XCTAssertEqual(AppVolume.clampedVolume(0.3), 0.3)
    }
}
