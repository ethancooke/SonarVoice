import Foundation
import Atomics
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The live parametric EQ: a bank of cascaded biquads processed on the realtime
/// audio thread, with a lock-free single-producer/single-consumer command ring
/// for parameter updates (see DECISIONS.md D-010).
///
/// Roles and threading contract:
/// - **Producer side** (`apply(bands:sampleRate:)`, `requestStateReset()`): call
///   from exactly one non-realtime thread at a time (the engine's control queue).
///   Coefficients are computed here, never on the audio thread. While the IO
///   consumer is inactive, commands are applied directly (the ring is not used).
///   While IO is running, commands go through the SPSC ring; a full ring retries
///   briefly then drops the remainder of that publish so the control queue can
///   never wedge behind `usleep` when the IO thread is not draining.
/// - **Consumer side** (`drainCommands()`, `processMono(_:frameCount:)`,
///   `resetState()`): call only from the realtime IO thread (or from the producer
///   after IO has stopped). No allocations, no locks, no ObjC — just pointer math
///   over preallocated storage and two atomic index loads per drain.
///
/// Everything is preallocated for `maxBands` at init; nothing grows or frees
/// while audio runs.
public final class RealtimeParametricEQ {

    public static let maxBands = 16

    // MARK: - Commands

    private enum CommandKind: UInt32 {
        case setCoefficients = 0   // index = band slot, payload = coefficients
        case setBandCount = 1      // index = new active band count
        case resetState = 2
    }

    private struct Command {
        var kind: UInt32
        var index: UInt32
        var coefficients: BiquadCoefficients

        init(kind: CommandKind, index: UInt32 = 0, coefficients: BiquadCoefficients = .identity) {
            self.kind = kind.rawValue
            self.index = index
            self.coefficients = coefficients
        }
    }

    // MARK: - SPSC ring buffer

    /// Power of two. 64 slots comfortably hold a full 16-band profile swap
    /// (16 coefficient commands + 1 band count + 1 reset) several times over.
    private static let ringCapacity = 64
    private static let ringMask = ringCapacity - 1

    private let ring: UnsafeMutablePointer<Command>
    /// Consumer (read) index — stored by the RT thread, loaded by the producer.
    private let head = ManagedAtomic<Int>(0)
    /// Producer (write) index — stored by the producer, loaded by the RT thread.
    private let tail = ManagedAtomic<Int>(0)
    /// True only while a HAL IOProc is running and will call `drainCommands()`.
    /// When false, the producer mutates consumer state directly so profile loads
    /// cannot fill the ring with nobody listening.
    private let ioConsumerActive = ManagedAtomic<Bool>(false)

    // MARK: - Consumer-owned processing state (RT thread only after start)

    private let coefficients: UnsafeMutablePointer<BiquadCoefficients>
    /// DF2T state, 2 doubles per band: z1, z2 (mono).
    private let state: UnsafeMutablePointer<Double>
    private var activeBandCount: Int = 0

    // MARK: - Lifecycle

    public init() {
        ring = .allocate(capacity: Self.ringCapacity)
        ring.initialize(repeating: Command(kind: .resetState), count: Self.ringCapacity)
        coefficients = .allocate(capacity: Self.maxBands)
        coefficients.initialize(repeating: .identity, count: Self.maxBands)
        state = .allocate(capacity: Self.maxBands * 2)
        state.initialize(repeating: 0, count: Self.maxBands * 2)
    }

    deinit {
        ring.deallocate()
        coefficients.deallocate()
        state.deallocate()
    }

    // MARK: - Producer API (single non-RT thread)

    /// Marks whether the realtime IO thread will drain the ring. Engine start
    /// sets this true immediately before `AudioDeviceStart`; stop sets it false
    /// after the IOProc is destroyed and drains any leftover commands.
    public func setIOConsumerActive(_ active: Bool) {
        if !active {
            drainCommands()
        }
        ioConsumerActive.store(active, ordering: .releasing)
    }

    /// Computes coefficients for `bands` and publishes them to the audio thread.
    /// Bands beyond `maxBands` are ignored. Returns the number of bands applied.
    @discardableResult
    public func apply(bands: [EQBand], sampleRate: Double) -> Int {
        let applied = Array(bands.prefix(Self.maxBands))
        if !ioConsumerActive.load(ordering: .acquiring) {
            applyImmediately(applied, sampleRate: sampleRate)
            return applied.count
        }
        for (index, band) in applied.enumerated() {
            let command = Command(kind: .setCoefficients,
                                  index: UInt32(index),
                                  coefficients: .forBand(band, sampleRate: sampleRate))
            if !push(command) {
                // IO stopped (or ring wedged). Fold the rest of this profile in
                // directly so the control queue is never stuck in usleep.
                if !ioConsumerActive.load(ordering: .acquiring) {
                    applyImmediately(applied, sampleRate: sampleRate)
                }
                return applied.count
            }
        }
        if !push(Command(kind: .setBandCount, index: UInt32(applied.count))) {
            if !ioConsumerActive.load(ordering: .acquiring) {
                applyImmediately(applied, sampleRate: sampleRate)
            }
        }
        return applied.count
    }

    /// Asks the audio thread to clear filter state (e.g. after a discontinuity).
    public func requestStateReset() {
        if !ioConsumerActive.load(ordering: .acquiring) {
            resetState()
            return
        }
        if !push(Command(kind: .resetState)) {
            if !ioConsumerActive.load(ordering: .acquiring) {
                resetState()
            }
        }
    }

    /// Bounded SPSC push. Returns false if the ring stayed full (IO stalled or
    /// stopped). Never spins without a cap.
    @discardableResult
    private func push(_ command: Command) -> Bool {
        // ~32 ms of 500 µs sleeps: enough for a healthy IO thread to drain a
        // full profile, not enough to freeze start/stop behind a dead consumer.
        for _ in 0..<64 {
            let currentTail = tail.load(ordering: .relaxed)
            let currentHead = head.load(ordering: .acquiring)
            if currentTail - currentHead < Self.ringCapacity {
                ring[currentTail & Self.ringMask] = command
                tail.store(currentTail + 1, ordering: .releasing)
                return true
            }
            if !ioConsumerActive.load(ordering: .acquiring) {
                return false
            }
            usleep(500)
        }
        return false
    }

    private func applyImmediately(_ bands: [EQBand], sampleRate: Double) {
        for (index, band) in bands.enumerated() {
            coefficients[index] = .forBand(band, sampleRate: sampleRate)
        }
        let newCount = bands.count
        if newCount > activeBandCount {
            for band in activeBandCount..<newCount {
                clearState(band: band)
            }
        }
        activeBandCount = newCount
    }

    // MARK: - Consumer API (realtime thread only)

    /// Applies all pending parameter commands. Call once at the top of each IO cycle.
    public func drainCommands() {
        var currentHead = head.load(ordering: .relaxed)
        let currentTail = tail.load(ordering: .acquiring)
        while currentHead < currentTail {
            let command = ring[currentHead & Self.ringMask]
            switch command.kind {
            case CommandKind.setCoefficients.rawValue:
                let index = Int(command.index)
                if index < Self.maxBands {
                    coefficients[index] = command.coefficients
                }
            case CommandKind.setBandCount.rawValue:
                let newCount = min(Int(command.index), Self.maxBands)
                // Clear state of bands entering the active set so they don't
                // replay stale history.
                if newCount > activeBandCount {
                    for band in activeBandCount..<newCount {
                        clearState(band: band)
                    }
                }
                activeBandCount = newCount
            case CommandKind.resetState.rawValue:
                resetState()
            default:
                break
            }
            currentHead += 1
        }
        head.store(currentHead, ordering: .releasing)
    }

    /// Clears all filter state. RT thread only.
    public func resetState() {
        for i in 0..<(Self.maxBands * 2) {
            state[i] = 0
        }
    }

    @inline(__always)
    private func clearState(band: Int) {
        let base = band * 2
        state[base] = 0
        state[base + 1] = 0
    }

    /// Processes a mono Float32 buffer in place through all active bands in
    /// series. Double math internally; per-band state flushed of denormals
    /// once per buffer.
    public func processMono(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        guard activeBandCount > 0, frameCount > 0 else { return }

        for band in 0..<activeBandCount {
            let c = coefficients[band]
            let base = band * 2
            var z1 = state[base]
            var z2 = state[base + 1]

            for frame in 0..<frameCount {
                let x = Double(buffer[frame])
                let y = c.b0 * x + z1
                z1 = c.b1 * x + z2 - c.a1 * y
                z2 = c.b2 * x - c.a2 * y
                buffer[frame] = Float32(y)
            }

            if abs(z1) < 1e-15 { z1 = 0 }
            if abs(z2) < 1e-15 { z2 = 0 }

            state[base] = z1
            state[base + 1] = z2
        }
    }
}
