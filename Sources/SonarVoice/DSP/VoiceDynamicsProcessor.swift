import Atomics
import Foundation

/// Precomputed non-realtime parameter bundle for `VoiceDynamicsProcessor`
/// (#10 Pre-FX Noise Gate / Expander, #11 Vocal Compressor, #12 Dynamic De-Esser).
///
/// Pure value type containing only scalar ballistics/thresholds and RBJ biquad
/// coefficients so realtime parameter updates perform zero allocations or trig.
public struct VoiceDynamicsParameters: Equatable, Sendable {
    public var sampleRate: Double

    // #10 Pre-FX Noise Gate / Downward Expander
    public var gateEnabled: Bool
    public var gateThresholdDB: Float
    public var gateRatio: Float
    public var gateFloorDB: Float
    public var gateEnvAttackCoeff: Float
    public var gateEnvReleaseCoeff: Float
    public var gateAttackCoeff: Float
    public var gateReleaseCoeff: Float

    // #11 Vocal Compressor
    public var compressorEnabled: Bool
    public var compressorThresholdDB: Float
    public var compressorRatio: Float
    public var compressorSlope: Float
    public var compressorKneeWidthDB: Float
    public var compressorEnvAttackCoeff: Float
    public var compressorEnvReleaseCoeff: Float
    public var compressorAttackCoeff: Float
    public var compressorReleaseCoeff: Float
    public var compressorMakeupLinear: Float

    // #12 Sidechain Dynamic De-Esser
    public var deEsserEnabled: Bool
    public var deEsserFrequencyHz: Double
    public var deEsserThresholdDB: Float
    public var deEsserMaxReductionDB: Float
    public var deEsserEnvAttackCoeff: Float
    public var deEsserEnvReleaseCoeff: Float
    public var deEsserAttackCoeff: Float
    public var deEsserReleaseCoeff: Float
    public var deEsserBandpass: BiquadCoefficients
    public var deEsserCutFilter: BiquadCoefficients

    public static let disabled = VoiceDynamicsParameters.make(from: .neutral, sampleRate: 48_000)

    /// Precomputes 1-pole time-constant coefficients, thresholds, ratios, makeup gain,
    /// and de-esser sidechain bandpass + cut coefficients off the realtime thread.
    public static func make(from settings: VoiceFXSettings, sampleRate: Double) -> VoiceDynamicsParameters {
        let safeRate = sanitizeSampleRate(sampleRate)
        let c = settings.clamped()

        let gateEnvReleaseSec = max(c.gateReleaseMs * 0.0005, 0.030)
        let compRatio = Float(c.compressorRatio)
        let compSlope = 1.0 - (1.0 / max(compRatio, 1.0))

        // Constant 0 dB peak-gain RBJ bandpass (Q = 1.4): covers the full natural /s/ and /sh/
        // sibilance band with exact unity gain & 0° phase at deEsserFrequencyHz so `x - k * bp(x)`
        // forms a passive zero-overshoot dynamic bell cut without touching lower vowels.
        let bandpass = constantPeakBandpass(frequency: c.deEsserFrequencyHz, q: 1.4, sampleRate: safeRate)
        let cutShelf = BiquadCoefficients.highShelf(
            frequency: c.deEsserFrequencyHz,
            gainDB: -c.deEsserMaxReductionDB,
            q: 0.707,
            sampleRate: safeRate
        )

        return VoiceDynamicsParameters(
            sampleRate: safeRate,
            gateEnabled: c.gateEnabled,
            gateThresholdDB: Float(c.gateThresholdDB),
            gateRatio: Float(c.gateRatio),
            gateFloorDB: 48.0,
            gateEnvAttackCoeff: GainMath.smoothingCoefficient(timeConstant: 0.0008, sampleRate: safeRate),
            gateEnvReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: gateEnvReleaseSec, sampleRate: safeRate),
            gateAttackCoeff: GainMath.smoothingCoefficient(timeConstant: c.gateAttackMs * 0.001, sampleRate: safeRate),
            gateReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: c.gateReleaseMs * 0.001, sampleRate: safeRate),
            compressorEnabled: c.compressorEnabled,
            compressorThresholdDB: Float(c.compressorThresholdDB),
            compressorRatio: compRatio,
            compressorSlope: compSlope,
            compressorKneeWidthDB: 6.0,
            compressorEnvAttackCoeff: GainMath.smoothingCoefficient(timeConstant: 0.001, sampleRate: safeRate),
            compressorEnvReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: 0.035, sampleRate: safeRate),
            compressorAttackCoeff: GainMath.smoothingCoefficient(timeConstant: c.compressorAttackMs * 0.001, sampleRate: safeRate),
            compressorReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: c.compressorReleaseMs * 0.001, sampleRate: safeRate),
            compressorMakeupLinear: GainMath.linearGain(fromDB: c.compressorMakeupDB),
            deEsserEnabled: c.deEsserEnabled,
            deEsserFrequencyHz: c.deEsserFrequencyHz,
            deEsserThresholdDB: Float(c.deEsserThresholdDB),
            deEsserMaxReductionDB: Float(c.deEsserMaxReductionDB),
            deEsserEnvAttackCoeff: GainMath.smoothingCoefficient(timeConstant: 0.0007, sampleRate: safeRate),
            deEsserEnvReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: 0.025, sampleRate: safeRate),
            deEsserAttackCoeff: GainMath.smoothingCoefficient(timeConstant: 0.0015, sampleRate: safeRate),
            deEsserReleaseCoeff: GainMath.smoothingCoefficient(timeConstant: 0.035, sampleRate: safeRate),
            deEsserBandpass: bandpass,
            deEsserCutFilter: cutShelf
        )
    }

    private static func sanitizeSampleRate(_ sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate >= 8_000.0 else { return 48_000.0 }
        return min(sampleRate, 192_000.0)
    }

    /// RBJ constant 0 dB peak-gain bandpass filter (`H(e^{j w0}) == 1 + 0j`).
    private static func constantPeakBandpass(
        frequency: Double,
        q: Double,
        sampleRate: Double
    ) -> BiquadCoefficients {
        let f = BiquadCoefficients.clampedFrequency(frequency, sampleRate: sampleRate)
        let clampedQ = BiquadCoefficients.clampedQ(q)
        let w0 = 2.0 * .pi * f / sampleRate
        let cosw0 = cos(w0)
        let alpha = sin(w0) / (2.0 * clampedQ)
        let a0 = 1.0 + alpha
        return BiquadCoefficients(
            b0: alpha / a0,
            b1: 0.0,
            b2: -alpha / a0,
            a1: (-2.0 * cosw0) / a0,
            a2: (1.0 - alpha) / a0
        )
    }
}

/// Realtime-safe vocal cleanup and dynamics processor:
/// - `processPreGate`: #10 Pre-FX Noise Gate / Downward Expander
/// - `processPostDynamics`: #11 Soft-Knee Vocal Compressor + #12 Sidechain Dynamic De-Esser
///
/// Publishes positive dB of active gain reduction for each stage via lock-free atomics.
public final class VoiceDynamicsProcessor {

    private static let ln10Over20: Float = 0.11512925465

    private let gateReductionBits = ManagedAtomic<UInt32>(Float(0).bitPattern)
    private let compressorReductionBits = ManagedAtomic<UInt32>(Float(0).bitPattern)
    private let deEsserReductionBits = ManagedAtomic<UInt32>(Float(0).bitPattern)

    private var params: VoiceDynamicsParameters = .disabled

    // Pre-gate envelope & smoothed dB reduction
    private var gateEnvelope: Float = 0.0
    private var gateReductionDB: Float = 0.0

    // Compressor envelope & smoothed dB reduction
    private var compEnvelope: Float = 0.0
    private var compReductionDB: Float = 0.0

    // De-esser sidechain DF2T state, envelope & smoothed dB reduction
    private var deEsserZ1: Double = 0.0
    private var deEsserZ2: Double = 0.0
    private var deEsserEnvelope: Float = 0.0
    private var deEsserReductionDB: Float = 0.0

    public init() {}

    /// Updates precomputed dynamics parameters (RT-safe pure value copy).
    public func applyParameters(_ params: VoiceDynamicsParameters) {
        self.params = params
    }

    /// Clears all envelope followers, biquad history, and meter atomics (RT-safe).
    public func resetState() {
        gateEnvelope = 0.0
        gateReductionDB = 0.0
        compEnvelope = 0.0
        compReductionDB = 0.0
        deEsserZ1 = 0.0
        deEsserZ2 = 0.0
        deEsserEnvelope = 0.0
        deEsserReductionDB = 0.0

        gateReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
        compressorReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
        deEsserReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
    }

    /// Latest gain reduction telemetry in positive dB (`0` when open / inactive).
    public func latestReductionsDB() -> (gate: Float, compressor: Float, deEsser: Float) {
        (
            gate: Float(bitPattern: gateReductionBits.load(ordering: .relaxed)),
            compressor: Float(bitPattern: compressorReductionBits.load(ordering: .relaxed)),
            deEsser: Float(bitPattern: deEsserReductionBits.load(ordering: .relaxed))
        )
    }

    /// #10 Pre-FX Noise Gate / Downward Expander.
    /// Bit-exact pass-through when `!params.gateEnabled`.
    public func processPreGate(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let p = params
        guard p.gateEnabled else {
            gateReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
            return
        }
        guard frameCount > 0 else { return }

        var env = gateEnvelope
        var redDB = gateReductionDB
        let ratioMinusOne = max(p.gateRatio - 1.0, 0.0)

        for i in 0..<frameCount {
            let raw = buffer[i]
            let x: Float = raw.isFinite ? raw : 0.0
            let absX = abs(x)

            let envCoeff = absX > env ? p.gateEnvAttackCoeff : p.gateEnvReleaseCoeff
            env += envCoeff * (absX - env)

            let levelDB: Float = 20.0 * log10f(max(env, 1e-7))
            let targetReductionDB: Float
            if levelDB >= p.gateThresholdDB {
                targetReductionDB = 0.0
            } else {
                let below = p.gateThresholdDB - levelDB
                targetReductionDB = min(below * ratioMinusOne, p.gateFloorDB)
            }

            // Opening (target < redDB) uses fast attack; closing uses smooth release.
            let smoothCoeff = targetReductionDB < redDB ? p.gateAttackCoeff : p.gateReleaseCoeff
            redDB += smoothCoeff * (targetReductionDB - redDB)

            if redDB > 0.0005 {
                let gain = expf(-redDB * Self.ln10Over20)
                buffer[i] = x * gain
            } else {
                buffer[i] = x
            }
        }

        if env < 1e-15 { env = 0.0 }
        if redDB < 1e-6 { redDB = 0.0 }
        gateEnvelope = env
        gateReductionDB = redDB
        gateReductionBits.store(redDB.bitPattern, ordering: .relaxed)
    }

    /// #11 Soft-Knee Vocal Compressor + #12 Sidechain Dynamic De-Esser.
    /// Bit-exact pass-through when both compressor and de-esser are disabled.
    public func processPostDynamics(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let p = params
        if !p.compressorEnabled {
            compressorReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
        }
        if !p.deEsserEnabled {
            deEsserReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
        }
        guard p.compressorEnabled || p.deEsserEnabled, frameCount > 0 else { return }

        if p.compressorEnabled {
            runCompressor(buffer, frameCount: frameCount, params: p)
        }
        if p.deEsserEnabled {
            runDeEsser(buffer, frameCount: frameCount, params: p)
        }
    }

    // MARK: - Internal Realtime Kernels

    private func runCompressor(
        _ buffer: UnsafeMutablePointer<Float32>,
        frameCount: Int,
        params p: VoiceDynamicsParameters
    ) {
        var env = compEnvelope
        var redDB = compReductionDB
        let kneeW = p.compressorKneeWidthDB
        let halfKnee = 0.5 * kneeW
        let invTwoKnee = 1.0 / (2.0 * kneeW)

        for i in 0..<frameCount {
            let raw = buffer[i]
            let x: Float = raw.isFinite ? raw : 0.0
            let absX = abs(x)

            let envCoeff = absX > env ? p.compressorEnvAttackCoeff : p.compressorEnvReleaseCoeff
            env += envCoeff * (absX - env)

            let levelDB: Float = 20.0 * log10f(max(env, 1e-7))
            let over = levelDB - p.compressorThresholdDB

            let targetReductionDB: Float
            if over <= -halfKnee {
                targetReductionDB = 0.0
            } else if over < halfKnee {
                let k = over + halfKnee
                targetReductionDB = p.compressorSlope * (k * k) * invTwoKnee
            } else {
                targetReductionDB = p.compressorSlope * over
            }

            let smoothCoeff = targetReductionDB > redDB ? p.compressorAttackCoeff : p.compressorReleaseCoeff
            redDB += smoothCoeff * (targetReductionDB - redDB)

            let gain = p.compressorMakeupLinear * expf(-redDB * Self.ln10Over20)
            let out = x * gain
            buffer[i] = out.isFinite ? out : 0.0
        }

        if env < 1e-15 { env = 0.0 }
        if redDB < 1e-6 { redDB = 0.0 }
        compEnvelope = env
        compReductionDB = redDB
        compressorReductionBits.store(redDB.bitPattern, ordering: .relaxed)
    }

    private func runDeEsser(
        _ buffer: UnsafeMutablePointer<Float32>,
        frameCount: Int,
        params p: VoiceDynamicsParameters
    ) {
        let bp = p.deEsserBandpass
        var z1 = deEsserZ1
        var z2 = deEsserZ2
        var env = deEsserEnvelope
        var redDB = deEsserReductionDB

        for i in 0..<frameCount {
            let raw = buffer[i]
            let x: Float = raw.isFinite ? raw : 0.0
            let xD = Double(x)

            let sibilantD = bp.b0 * xD + z1
            z1 = bp.b1 * xD + z2 - bp.a1 * sibilantD
            z2 = bp.b2 * xD - bp.a2 * sibilantD
            let sibilant = Float(sibilantD)
            let absSib = abs(sibilant)

            let envCoeff = absSib > env ? p.deEsserEnvAttackCoeff : p.deEsserEnvReleaseCoeff
            env += envCoeff * (absSib - env)

            let scDB: Float = 20.0 * log10f(max(env, 1e-7))
            let targetReductionDB: Float
            if scDB > p.deEsserThresholdDB {
                targetReductionDB = min(scDB - p.deEsserThresholdDB, p.deEsserMaxReductionDB)
            } else {
                targetReductionDB = 0.0
            }

            let smoothCoeff = targetReductionDB > redDB ? p.deEsserAttackCoeff : p.deEsserReleaseCoeff
            redDB += smoothCoeff * (targetReductionDB - redDB)

            if redDB > 0.0005 {
                let cutFraction: Float = 1.0 - expf(-redDB * Self.ln10Over20)
                let out = x - cutFraction * sibilant
                buffer[i] = out.isFinite ? out : 0.0
            } else {
                buffer[i] = x
            }
        }

        if abs(z1) < 1e-15 { z1 = 0.0 }
        if abs(z2) < 1e-15 { z2 = 0.0 }
        if env < 1e-15 { env = 0.0 }
        if redDB < 1e-6 { redDB = 0.0 }

        deEsserZ1 = z1
        deEsserZ2 = z2
        deEsserEnvelope = env
        deEsserReductionDB = redDB
        deEsserReductionBits.store(redDB.bitPattern, ordering: .relaxed)
    }
}
