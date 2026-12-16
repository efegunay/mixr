import Accelerate
import CoreAudio
import Foundation

// Live spectrum of one app's audio for deckOS's EQ page (deckOS docs/protocol.md 9.2 `spectrum.*`,
// docs/security.md 8). Only levels per frequency band leave Mixr, never the audio itself.

/// The bands Mixr reports: `count` bands spaced evenly in octaves from `lowHz` to `highHz`, each a
/// level 0...255 for `floorDB`...0 dBFS (a full-scale sine is 0 dBFS).
enum SpectrumBands {
    static let count = 48
    static let lowHz = 20.0
    static let highHz = 20000.0
    static let floorDB = -90.0
    /// Frames per second sent to a client.
    static let fps = 20

    /// `count + 1` band edges in Hz.
    static let edges: [Double] = (0...count).map { lowHz * pow(highHz / lowHz, Double($0) / Double(count)) }

    /// 0...255 for a level in dBFS.
    static func level(_ db: Double) -> UInt8 {
        guard db.isFinite else { return 0 }
        let v = (db - floorDB) / -floorDB * 255
        return UInt8(min(max(v.rounded(), 0), 255))
    }
}

/// Mono samples from the IO thread for the main thread, without locks: the IO thread writes
/// samples and then publishes how many it has written (release); the reader copies the latest
/// ones after reading that count (acquire). A reader slower than a whole ring may see a torn
/// block, which only blurs one frame of a picture.
final class SpectrumRing: @unchecked Sendable {
    /// A power of two, four FFT blocks.
    static let capacity = 16384
    private let samples: UnsafeMutablePointer<Float32>
    private let written: UnsafeMutablePointer<Int>

    init() {
        samples = .allocate(capacity: Self.capacity)
        samples.initialize(repeating: 0, count: Self.capacity)
        written = .allocate(capacity: 1)
        written.initialize(to: 0)
    }

    deinit {
        samples.deallocate()
        written.deallocate()
    }

    /// IO thread only. `value(i)` is the mono sample of frame i.
    @inline(__always)
    func append(frames: Int, _ value: (Int) -> Float32) {
        guard frames > 0 else { return }
        var n = written.pointee   // only this thread writes it
        for i in 0..<frames {
            samples[n & (Self.capacity - 1)] = value(i)
            n &+= 1
        }
        mixr_atomic_store_long_release(written, n)
    }

    /// Copies the latest `count` samples, oldest first; false until that many were written.
    func copyLatest(into buffer: UnsafeMutablePointer<Float32>, count: Int) -> Bool {
        let n = mixr_atomic_load_long_acquire(written)
        guard count <= Self.capacity, n >= count else { return false }
        for i in 0..<count { buffer[i] = samples[(n - count + i) & (Self.capacity - 1)] }
        return true
    }
}

/// The IO-thread work of an analysis tap: the average of the tap's channels into the ring, and
/// silence to the aggregate's output (the tap is unmuted, so the app is still heard as usual).
/// No allocation, locks, logging, async or Objective-C here.
enum SpectrumRenderer {
    static func makeIOBlock(tapChannels: Int, ring: SpectrumRing) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in
            render(input: input, output: output, tapChannels: tapChannels, ring: ring)
        }
    }

    static func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>,
                       tapChannels: Int, ring: SpectrumRing) {
        for buffer in UnsafeMutableAudioBufferListPointer(output) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var total = 0
        for buffer in inputs { total += Int(buffer.mNumberChannels) }
        let first = max(0, total - tapChannels)
        // The tap's channels are the last ones; find the buffer holding the first of them and
        // read every tap channel in that buffer (a stereo mixdown tap delivers one buffer).
        var base = 0
        for buffer in inputs {
            let channels = Int(buffer.mNumberChannels)
            defer { base += channels }
            guard base + channels > first, channels > 0,
                  let data = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let from = max(first - base, 0)
            let used = channels - from
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
            let scale = 1 / Float32(used)
            ring.append(frames: frames) { frame in
                var sum: Float32 = 0
                for c in from..<channels { sum += data[frame * channels + c] }
                return sum * scale
            }
            return
        }
    }
}

/// Levels per band from the latest samples: Hann window, real FFT (vDSP), the loudest bin in
/// each band (or the nearest bin for bands narrower than one bin). Main thread; reuses its
/// buffers.
final class SpectrumAnalyzer {
    static let log2n: vDSP_Length = 12
    static let size = 1 << Int(log2n)

    private let setup: FFTSetup
    private var window = [Float32](repeating: 0, count: size)
    private var block = [Float32](repeating: 0, count: size)
    private var real = [Float32](repeating: 0, count: size / 2)
    private var imag = [Float32](repeating: 0, count: size / 2)
    private var power = [Float32](repeating: 0, count: size / 2)

    init?() {
        guard let setup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// nil until the ring holds a whole block.
    func levels(from ring: SpectrumRing, sampleRate: Double) -> [UInt8]? {
        let ok = block.withUnsafeMutableBufferPointer { ring.copyLatest(into: $0.baseAddress!, count: Self.size) }
        guard ok else { return nil }
        return levels(of: block, sampleRate: sampleRate)
    }

    /// Levels of one block of `size` samples.
    func levels(of samples: [Float32], sampleRate: Double) -> [UInt8] {
        precondition(samples.count == Self.size)
        let n = Self.size
        var windowed = [Float32](repeating: 0, count: n)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(n / 2))
                }
                vDSP_fft_zrip(setup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                // Bin 0 packs DC and Nyquist; neither is drawn.
                split.imagp[0] = 0
                split.realp[0] = 0
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n / 2))
            }
        }
        // A full-scale sine: zrip gives 2x the DFT, the Hann window halves it, the DFT of a sine
        // of amplitude 1 is n/2: n/2 in all.
        let fullScale = Double(n) / 2
        let hzPerBin = sampleRate / Double(n)
        let edges = SpectrumBands.edges
        return (0..<SpectrumBands.count).map { b in
            let lo = edges[b] / hzPerBin, hi = edges[b + 1] / hzPerBin
            let first = max(Int(lo.rounded(.up)), 1), last = min(Int(hi.rounded(.down)), n / 2 - 1)
            var most: Float32 = 0
            if first <= last {
                for k in first...last { most = max(most, power[k]) }
            } else {
                let k = min(max(Int(((lo + hi) / 2).rounded()), 1), n / 2 - 1)
                most = power[k]
            }
            return SpectrumBands.level(20 * log10(max(Double(most).squareRoot(), 1e-12) / fullScale))
        }
    }
}

/// Who may see the spectrum of which app: a lease per connection, renewed by the client
/// (`spectrum.start` again) and ended when not renewed in time, by `spectrum.stop`, or when the
/// connection closes. Pure, so tests can drive the clock.
struct SpectrumLeases {
    /// Longest lease a client may ask for (deckOS security.md 8).
    static let maxSeconds = 10.0

    struct Lease: Equatable {
        var appID: String
        var until: Date
    }

    private(set) var bySession: [Int: Lease] = [:]

    /// One app per connection: a lease for another app replaces the old one.
    mutating func start(session: Int, appID: String, seconds: Double, now: Date) {
        bySession[session] = Lease(appID: appID, until: now.addingTimeInterval(min(seconds, Self.maxSeconds)))
    }

    mutating func stop(session: Int) { bySession[session] = nil }

    /// Ends leases that ran out.
    mutating func expire(now: Date) { bySession = bySession.filter { $0.value.until > now } }

    /// Apps someone watches.
    var appIDs: Set<String> { Set(bySession.values.map(\.appID)) }

    func sessions(watching appID: String) -> [Int] {
        bySession.filter { $0.value.appID == appID }.map(\.key).sorted()
    }
}
