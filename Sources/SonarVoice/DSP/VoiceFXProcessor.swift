import Atomics
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Complete real-time Voice FX rack (#1–#12), processed in-place on the HAL IO
/// thread right before `RealtimeParametricEQ`.
///
/// Signal order when `isEnabled` is true:
/// 1. Pre-FX Noise Gate / Downward Expander (#10)
/// 2. Pitch + Formant Shifter & Sub-Octave / Harmony Layering (#1, #2)
/// 3. Texture & Character FX: Growl, 8-Band Vocoder, Ring Mod, Bitcrusher, Chorus (#3–#7)
/// 4. Vocal Compressor + Sidechain Dynamic De-Esser (#11, #12)
/// 5. Space & Environment FX: Slapback/Echo Delay + 4-Style Reverb (#8, #9)
/// 6. Global Wet/Dry Mix blend
///
/// When `isEnabled` is false (the default), `processMono` returns immediately
/// (0 ms algorithmic latency, bit-exact pass-through).
///
/// Threading contract mirrors `RealtimeParametricEQ`:
/// - Producer (`apply(settings:sampleRate:)`, `requestStateReset()`): single non-RT
///   control queue. Precomputes pure value-type parameter snapshots and publishes
///   them over a lock-free SPSC ring buffer.
/// - Consumer (`drainCommands()`, `processMono(_:frameCount:)`, `resetState()`):
///   realtime IO thread only (or producer while IO is inactive). Zero allocations,
///   zero locks, zero ObjC.
public final class VoiceFXProcessor {

    private struct Command {
        var isReset: Bool
        var isEnabled: Bool
        var globalMix: Float
        var pitch: VoicePitchParameters
        var dynamics: VoiceDynamicsParameters
        var texture: VoiceTextureParameters
        var space: VoiceSpaceParameters

        static let neutral = Command(
            isReset: false,
            isEnabled: false,
            globalMix: 1.0,
            pitch: .disabled,
            dynamics: .disabled,
            texture: .neutral,
            space: .neutral
        )

        static let reset = Command(
            isReset: true,
            isEnabled: false,
            globalMix: 1.0,
            pitch: .disabled,
            dynamics: .disabled,
            texture: .neutral,
            space: .neutral
        )
    }

    private static let ringCapacity = 16
    private static let ringMask = ringCapacity - 1
    private static let dryCapacity = 8_192

    private let ring: UnsafeMutablePointer<Command>
    private let head = ManagedAtomic<Int>(0)
    private let tail = ManagedAtomic<Int>(0)
    private let ioConsumerActive = ManagedAtomic<Bool>(false)

    private let dryScratch: UnsafeMutablePointer<Float32>
    private let pitchShifter: VoicePitchFormantShifter
    private let dynamics: VoiceDynamicsProcessor
    private let texture: VoiceTextureProcessor
    private let space: VoiceSpaceProcessor

    private var activeEnabled: Bool = false
    private var activeGlobalMix: Float = 1.0
    private var wasEnabled: Bool = false

    public init(maxSampleRate: Double = 96_000) {
        ring = .allocate(capacity: Self.ringCapacity)
        ring.initialize(repeating: .neutral, count: Self.ringCapacity)
        dryScratch = .allocate(capacity: Self.dryCapacity)
        dryScratch.initialize(repeating: 0, count: Self.dryCapacity)
        pitchShifter = VoicePitchFormantShifter(maxSampleRate: maxSampleRate)
        dynamics = VoiceDynamicsProcessor()
        texture = VoiceTextureProcessor(maxSampleRate: maxSampleRate)
        space = VoiceSpaceProcessor(maxSampleRate: maxSampleRate)
    }

    deinit {
        ring.deallocate()
        dryScratch.deallocate()
    }

    // MARK: - Producer API (controlQueue only)

    public func setIOConsumerActive(_ active: Bool) {
        if !active {
            drainCommands()
        }
        ioConsumerActive.store(active, ordering: .releasing)
    }

    public func apply(settings: VoiceFXSettings, sampleRate: Double) {
        let clamped = settings.clamped()
        let cmd = Command(
            isReset: false,
            isEnabled: clamped.isEnabled,
            globalMix: Float(clamped.globalMix),
            pitch: VoicePitchParameters.make(from: clamped, sampleRate: sampleRate),
            dynamics: VoiceDynamicsParameters.make(from: clamped, sampleRate: sampleRate),
            texture: VoiceTextureParameters.make(from: clamped, sampleRate: sampleRate),
            space: VoiceSpaceParameters.make(from: clamped, sampleRate: sampleRate)
        )
        if !ioConsumerActive.load(ordering: .acquiring) {
            applyCommandImmediately(cmd)
            return
        }
        if !push(cmd), !ioConsumerActive.load(ordering: .acquiring) {
            applyCommandImmediately(cmd)
        }
    }

    public func requestStateReset() {
        if !ioConsumerActive.load(ordering: .acquiring) {
            resetState()
            return
        }
        if !push(.reset), !ioConsumerActive.load(ordering: .acquiring) {
            resetState()
        }
    }

    public func latestMeterSnapshot() -> VoiceFXMeterSnapshot {
        guard activeEnabled || ioConsumerActive.load(ordering: .relaxed) else {
            return .zero
        }
        let red = dynamics.latestReductionsDB()
        let pitch = pitchShifter.latestDetectedPitchHz()
        return VoiceFXMeterSnapshot(
            gateReductionDB: red.gate,
            compressorReductionDB: red.compressor,
            deEsserReductionDB: red.deEsser,
            detectedPitchHz: pitch
        )
    }

    @discardableResult
    private func push(_ command: Command) -> Bool {
        for _ in 0..<32 {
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

    private func applyCommandImmediately(_ command: Command) {
        if command.isReset {
            resetState()
            return
        }
        activeEnabled = command.isEnabled
        activeGlobalMix = command.globalMix
        pitchShifter.applyParameters(command.pitch)
        dynamics.applyParameters(command.dynamics)
        texture.applyParameters(command.texture)
        space.applyParameters(command.space)
        if !activeEnabled {
            resetState()
        }
    }

    // MARK: - Realtime Consumer API (HAL IO thread only)

    public func drainCommands() {
        var currentHead = head.load(ordering: .relaxed)
        let currentTail = tail.load(ordering: .acquiring)
        while currentHead < currentTail {
            let cmd = ring[currentHead & Self.ringMask]
            if cmd.isReset {
                resetState()
            } else {
                activeEnabled = cmd.isEnabled
                activeGlobalMix = cmd.globalMix
                pitchShifter.applyParameters(cmd.pitch)
                dynamics.applyParameters(cmd.dynamics)
                texture.applyParameters(cmd.texture)
                space.applyParameters(cmd.space)
            }
            currentHead += 1
        }
        head.store(currentHead, ordering: .releasing)
    }

    public func resetState() {
        pitchShifter.resetState()
        dynamics.resetState()
        texture.resetState()
        space.resetState()
    }

    public func processMono(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        guard frameCount > 0 else { return }
        guard activeEnabled else {
            if wasEnabled {
                resetState()
                wasEnabled = false
            }
            return
        }
        if !wasEnabled {
            resetState()
            wasEnabled = true
        }

        let wetMix = min(max(activeGlobalMix, 0.0), 1.0)
        if wetMix <= 0.0001 {
            return
        }

        var offset = 0
        while offset < frameCount {
            let chunk = min(frameCount - offset, Self.dryCapacity)
            let chunkPtr = buffer.advanced(by: offset)
            let needsDryBlend = wetMix < 0.9999
            if needsDryBlend {
                for i in 0..<chunk {
                    dryScratch[i] = chunkPtr[i]
                }
            }

            dynamics.processPreGate(chunkPtr, frameCount: chunk)
            pitchShifter.processMono(chunkPtr, frameCount: chunk)
            texture.processMono(chunkPtr, frameCount: chunk)
            dynamics.processPostDynamics(chunkPtr, frameCount: chunk)
            space.processMono(chunkPtr, frameCount: chunk)

            if needsDryBlend {
                let dryMix = 1.0 - wetMix
                for i in 0..<chunk {
                    chunkPtr[i] = dryScratch[i] * dryMix + chunkPtr[i] * wetMix
                }
            }
            offset += chunk
        }
    }
}
