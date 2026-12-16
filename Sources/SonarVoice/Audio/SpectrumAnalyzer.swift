import Foundation
import Atomics
import os.log

/// Bridges the realtime render path to FFT analysis.
///
/// Realtime side (`capturePre`/`capturePost`): lock-free mono ring writes only —
/// no allocations, no locks. Gated by `enabled`.
///
/// Analysis side: timer on a utility queue → spectrum bins via `onSnapshot`.
final class SpectrumAnalyzer {

    static let updateRate = 20.0

    /// ~5.86 Hz/bin yields 8192-pt FFT at 44.1/48 kHz (~170 ms window — twice as
    /// responsive for live speech as 16384-pt while still resolving low bands cleanly)
    /// and scales up at 88.2/96/192 kHz.
    static let targetHzPerBin = 5.86
    static let minFFTSize = 4096
    static let maxFFTSize = 65536
    /// Smooth release rate for display ballistics (instant attack, ~45 dB/sec fall).
    static let releaseDBPerSecond: Float = 45.0

    static func fftSize(forSampleRate sampleRate: Double) -> Int {
        let safeRate = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 48_000.0
        let target = Int((safeRate / targetHzPerBin).rounded())
        var pow2 = 1
        while pow2 < target { pow2 <<= 1 }
        let lower = pow2 >> 1
        let nearest = (lower >= 1 && (target - lower) < (pow2 - target)) ? lower : pow2
        return max(minFFTSize, min(maxFFTSize, nearest))
    }

    let enabled = ManagedAtomic<Bool>(false)

    var onSnapshot: (([Float], [Float]) -> Void)?

    private let logger = Logger(subsystem: "com.sonarvoice.audio", category: "Spectrum")
    private let preRing = SampleRing(capacity: maxFFTSize)
    private let postRing = SampleRing(capacity: maxFFTSize)
    private let queue = DispatchQueue(label: "com.sonarvoice.audio.spectrum", qos: .utility)

    private var timer: DispatchSourceTimer?
    private var processor: SpectrumProcessor?
    private var preWindow = [Float]()
    private var postWindow = [Float]()
    private var scratch = [Float](repeating: 0, count: maxFFTSize)
    private var preFFTInput = [Float](repeating: 0, count: maxFFTSize)
    private var postFFTInput = [Float](repeating: 0, count: maxFFTSize)
    private var preBins = [Float]()
    private var postBins = [Float]()
    private var smoothedPreBins = [Float]()
    private var smoothedPostBins = [Float]()
    private var floorBins = [Float]()
    private var currentFFTSize = minFFTSize

    // MARK: - Realtime side

    @inline(__always)
    func capturePre(_ samples: UnsafePointer<Float32>, frames: Int) {
        preRing.writeMono(samples, frames: frames)
    }

    @inline(__always)
    func capturePost(_ samples: UnsafePointer<Float32>, frames: Int) {
        postRing.writeMono(samples, frames: frames)
    }

    // MARK: - Lifecycle

    /// Synchronously flushes pending lifecycle work on `queue` and reports
    /// whether the 20 Hz analysis timer is currently armed (unit-test hook).
    var isTimerActive: Bool {
        queue.sync { timer != nil }
    }

    func setEnabled(_ isEnabled: Bool) {
        enabled.store(isEnabled, ordering: .relaxed)
        queue.async {
            if isEnabled {
                // Resume without purging: while disabled the realtime taps kept
                // writing, so the rings already hold live audio and the first
                // tick publishes a full window instantly. (Purging here forced
                // an FFT-window refill — a ~341 ms @ 48 kHz frozen visualizer
                // on every reopen; regression vs. the always-running timer.)
                if self.processor != nil, self.timer == nil {
                    self.armTimer()
                }
            } else {
                self.timer?.cancel()
                self.timer = nil
                // Purge while hidden instead: nothing can publish (timer is
                // gone), and the next resume can only ever drain audio
                // captured *after* this point — no stale frames can flash.
                self.clearWindowsAndRings()
            }
        }
    }

    func start(sampleRate: Double) {
        queue.async {
            self.timer?.cancel()
            self.timer = nil

            let size = Self.fftSize(forSampleRate: sampleRate)
            self.currentFFTSize = size
            let processor = SpectrumProcessor(fftSize: size, sampleRate: sampleRate)
            self.processor = processor
            self.clearWindowsAndRings()
            if let processor {
                self.preBins = [Float](repeating: SpectrumProcessor.floorDB, count: processor.binCount)
                self.postBins = self.preBins
                self.smoothedPreBins = self.preBins
                self.smoothedPostBins = self.preBins
                self.floorBins = self.preBins
            }

            if self.processor != nil, self.enabled.load(ordering: .relaxed) {
                self.armTimer()
            }
            self.logger.info(
                "Spectrum analysis started (\(size)-pt FFT @ \(sampleRate) Hz)"
            )
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.processor = nil
        }
    }

    private func armTimer() {
        self.timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / Self.updateRate, leeway: .milliseconds(8))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func clearWindowsAndRings() {
        preWindow.removeAll(keepingCapacity: true)
        postWindow.removeAll(keepingCapacity: true)
        for i in smoothedPreBins.indices { smoothedPreBins[i] = SpectrumProcessor.floorDB }
        for i in smoothedPostBins.indices { smoothedPostBins[i] = SpectrumProcessor.floorDB }

        scratch.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress, !ptr.isEmpty else { return }
            while preRing.read(into: base, maxCount: ptr.count) > 0 {}
            while postRing.read(into: base, maxCount: ptr.count) > 0 {}
        }
    }

    /// Instant attack, smooth linear dB release so voice transients react immediately
    /// without flickering wildly between syllables.
    private static func applyBallistics(raw: [Float], into smoothed: inout [Float], decayDB: Float) {
        if smoothed.count != raw.count {
            smoothed = raw
            return
        }
        let floor = SpectrumProcessor.floorDB
        for i in raw.indices {
            let next = raw[i]
            if next >= smoothed[i] {
                smoothed[i] = next
            } else {
                smoothed[i] = max(next, max(smoothed[i] - decayDB, floor))
            }
        }
    }

    // MARK: - Analysis

    private func tick() {
        guard enabled.load(ordering: .relaxed), let processor else { return }

        drainFFT(ring: preRing, into: &preWindow)
        drainFFT(ring: postRing, into: &postWindow)

        let size = currentFFTSize
        let decayDB = Self.releaseDBPerSecond / Float(Self.updateRate)
        if preWindow.count >= size || postWindow.count >= size {
            let pre: [Float]
            if preWindow.count >= size {
                copyLast(size, from: preWindow, into: &preFFTInput)
                preFFTInput.withUnsafeBufferPointer { ptr in
                    _ = processor.process(
                        UnsafeBufferPointer(start: ptr.baseAddress!, count: size),
                        into: &preBins
                    )
                }
                Self.applyBallistics(raw: preBins, into: &smoothedPreBins, decayDB: decayDB)
                pre = smoothedPreBins
            } else {
                pre = floorBins
            }
            let post: [Float]
            if postWindow.count >= size {
                copyLast(size, from: postWindow, into: &postFFTInput)
                postFFTInput.withUnsafeBufferPointer { ptr in
                    _ = processor.process(
                        UnsafeBufferPointer(start: ptr.baseAddress!, count: size),
                        into: &postBins
                    )
                }
                Self.applyBallistics(raw: postBins, into: &smoothedPostBins, decayDB: decayDB)
                post = smoothedPostBins
            } else {
                post = floorBins
            }
            // Copy on publish so listeners can retain snapshots without racing
            // the next tick’s in-place bin buffers.
            onSnapshot?(Array(pre), Array(post))
        }
    }

    /// Copies the last `count` samples of `source` into `dest[0..<count]`.
    private func copyLast(_ count: Int, from source: [Float], into dest: inout [Float]) {
        precondition(source.count >= count)
        if dest.count < count {
            dest = [Float](repeating: 0, count: count)
        }
        let start = source.count - count
        for i in 0..<count {
            dest[i] = source[start + i]
        }
    }

    private func drainFFT(ring: SampleRing, into window: inout [Float]) {
        let maxKeep = currentFFTSize
        let read = scratch.withUnsafeMutableBufferPointer { ptr in
            ring.read(into: ptr.baseAddress!, maxCount: min(maxKeep, ptr.count))
        }
        guard read > 0 else { return }
        window.append(contentsOf: scratch[0..<read])
        if window.count > maxKeep {
            window.removeFirst(window.count - maxKeep)
        }
    }
}
