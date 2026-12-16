import Foundation

/// Inline 8-band coefficient bank for the channel vocoder so parameter snapshots
/// stay pure stack/register value types with zero heap or ARC traffic on the IO thread.
public struct VocoderCoefficientBank: Equatable, Sendable {
    public static let bandCount = 8

    public var b0: BiquadCoefficients
    public var b1: BiquadCoefficients
    public var b2: BiquadCoefficients
    public var b3: BiquadCoefficients
    public var b4: BiquadCoefficients
    public var b5: BiquadCoefficients
    public var b6: BiquadCoefficients
    public var b7: BiquadCoefficients

    public static let identity = VocoderCoefficientBank(
        b0: .identity, b1: .identity, b2: .identity, b3: .identity,
        b4: .identity, b5: .identity, b6: .identity, b7: .identity
    )

    @inline(__always)
    public func band(_ index: Int) -> BiquadCoefficients {
        switch index {
        case 0: b0
        case 1: b1
        case 2: b2
        case 3: b3
        case 4: b4
        case 5: b5
        case 6: b6
        default: b7
        }
    }
}

/// Precomputed realtime parameter snapshot for `VoiceTextureProcessor` (#3–#7).
/// Built off the audio thread via `make(from:sampleRate:)`.
public struct VoiceTextureParameters: Equatable, Sendable {
    public let isActive: Bool

    // #3 Saturation / Overdrive / Growl
    public let driveEnabled: Bool
    public let driveGain: Double
    public let driveAsymBias: Double
    public let driveBiasOffset: Double
    public let driveMakeup: Double
    public let driveLowShelf: BiquadCoefficients
    public let driveHighShelf: BiquadCoefficients

    // #5 8-Band Channel Vocoder / Pitch-Locked Robotizer
    public let robotizeEnabled: Bool
    public let robotPhaseIncrement: Double
    public let robotMix: Float
    public let vocoderAttackCoeff: Float
    public let vocoderReleaseCoeff: Float
    public let vocoderSmoothCoeff: Float
    public let vocoderAnalysisBands: VocoderCoefficientBank
    public let vocoderSynthesisBands: VocoderCoefficientBank

    // #4 Ring Modulator
    public let ringModEnabled: Bool
    public let ringModPhaseIncrement: Double
    public let ringModMix: Float

    // #6 Bitcrusher & Sample-Rate Decimator
    public let crusherEnabled: Bool
    public let crusherHalfLevels: Float
    public let crusherInvHalfLevels: Float
    public let downsampleFactor: Int
    public let crusherMix: Float

    // #7 Dual-LFO Chorus / Micro-Doubler
    public let chorusEnabled: Bool
    public let chorusPhaseIncrement: Double
    public let chorusCenterDelaySamples: Double
    public let chorusExcursionSamples: Double
    public let chorusMix: Float

    public static let neutral = VoiceTextureParameters.make(from: .neutral, sampleRate: 48_000)

    /// Precomputes all filter coefficients, oscillator increments, and mix weights off the RT thread.
    public static func make(from settings: VoiceFXSettings, sampleRate: Double) -> VoiceTextureParameters {
        let sr = (sampleRate.isFinite && sampleRate >= 8_000.0) ? min(sampleRate, 192_000.0) : 48_000.0

        let driveAmount = sanitize(settings.driveAmount, fallback: 0.0, min: 0.0, max: 1.0)
        let driveTone = sanitize(settings.driveTone, fallback: 0.0, min: -1.0, max: 1.0)
        let driveGain = 1.0 + driveAmount * 7.5
        let driveBias = 0.24 * driveAmount
        let biasOffset = tanh(driveBias)
        // Auto-level compensation keeps Drive 0% -> 100% rich in harmonics without a jarring +10 dB loudness spike.
        let driveMakeup = 1.0 / ((1.0 + biasOffset) * pow(driveGain, 0.48))

        // Asymmetric tilt: boost modestly (+3.5 dB max) and cut more deeply (-9...-10.5 dB)
        // so dark growl (-1) and bright walkie-talkie (+1) are distinct without exploding peak gain.
        let lowTiltDB = driveTone < 0.0 ? (-driveTone * 3.5) : (-driveTone * 9.0)
        let highTiltDB = driveTone >= 0.0 ? (driveTone * 3.5) : (driveTone * 10.5)
        let driveLow = BiquadCoefficients.lowShelf(frequency: 300.0, gainDB: lowTiltDB, q: 0.707, sampleRate: sr)
        let driveHigh = BiquadCoefficients.highShelf(frequency: 1_900.0, gainDB: highTiltDB, q: 0.707, sampleRate: sr)

        let robotFreq = sanitize(settings.robotFrequencyHz, fallback: 110.0, min: 55.0, max: 330.0)
        let robotMix = Float(sanitize(settings.robotMix, fallback: 1.0, min: 0.0, max: 1.0))
        let analysisBands = makeVocoderBank(q: 3.2, sampleRate: sr)
        let synthesisBands = makeVocoderBank(q: 3.8, sampleRate: sr)
        let vocAttack = GainMath.smoothingCoefficient(timeConstant: 0.0025, sampleRate: sr)
        let vocRelease = GainMath.smoothingCoefficient(timeConstant: 0.014, sampleRate: sr)
        let vocSmooth = GainMath.smoothingCoefficient(timeConstant: 0.0014, sampleRate: sr)

        let ringFreq = sanitize(settings.ringModFrequencyHz, fallback: 90.0, min: 20.0, max: 800.0)
        let ringMix = Float(sanitize(settings.ringModMix, fallback: 0.5, min: 0.0, max: 1.0))

        let bitDepth = sanitize(settings.bitDepth, fallback: 8.0, min: 4.0, max: 16.0)
        let halfLevels = Float(pow(2.0, bitDepth - 1.0))
        let dsFactor = min(max(settings.downsampleFactor, 1), 16)
        let crusherMix = Float(sanitize(settings.crusherMix, fallback: 0.6, min: 0.0, max: 1.0))

        let chorusRate = sanitize(settings.chorusRateHz, fallback: 0.8, min: 0.1, max: 5.0)
        let chorusDepthMs = sanitize(settings.chorusDepthMs, fallback: 6.0, min: 1.0, max: 15.0)
        let chorusMix = Float(sanitize(settings.chorusMix, fallback: 0.35, min: 0.0, max: 1.0))

        let active = settings.driveEnabled
            || settings.robotizeEnabled
            || settings.ringModEnabled
            || settings.crusherEnabled
            || settings.chorusEnabled

        return VoiceTextureParameters(
            isActive: active,
            driveEnabled: settings.driveEnabled,
            driveGain: driveGain,
            driveAsymBias: driveBias,
            driveBiasOffset: biasOffset,
            driveMakeup: driveMakeup,
            driveLowShelf: driveLow,
            driveHighShelf: driveHigh,
            robotizeEnabled: settings.robotizeEnabled,
            robotPhaseIncrement: robotFreq / sr,
            robotMix: robotMix,
            vocoderAttackCoeff: vocAttack,
            vocoderReleaseCoeff: vocRelease,
            vocoderSmoothCoeff: vocSmooth,
            vocoderAnalysisBands: analysisBands,
            vocoderSynthesisBands: synthesisBands,
            ringModEnabled: settings.ringModEnabled,
            ringModPhaseIncrement: ringFreq / sr,
            ringModMix: ringMix,
            crusherEnabled: settings.crusherEnabled,
            crusherHalfLevels: halfLevels,
            crusherInvHalfLevels: 1.0 / halfLevels,
            downsampleFactor: dsFactor,
            crusherMix: crusherMix,
            chorusEnabled: settings.chorusEnabled,
            chorusPhaseIncrement: chorusRate / sr,
            chorusCenterDelaySamples: 0.012 * sr,
            chorusExcursionSamples: (chorusDepthMs * 0.5 * 0.001) * sr,
            chorusMix: chorusMix
        )
    }

    private static func sanitize(_ value: Double, fallback: Double, min lo: Double, max hi: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, lo), hi)
    }

    /// Constant-0-dB-peak RBJ bandpass filter (`H(s) = (s/Q) / (s^2 + s/Q + 1)`).
    private static func bandPass(frequency: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        let f = Swift.min(Swift.max(frequency, 20.0), sampleRate * 0.44)
        let clampedQ = Swift.min(Swift.max(q, 0.25), 20.0)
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

    /// Builds 8 logarithmically spaced bandpass filters spanning `180...5600 Hz`.
    private static func makeVocoderBank(q: Double, sampleRate: Double) -> VocoderCoefficientBank {
        let minHz = 180.0
        let maxHz = 5_600.0
        let ratio = maxHz / minHz
        return VocoderCoefficientBank(
            b0: bandPass(frequency: minHz * pow(ratio, 0.0 / 7.0), q: q, sampleRate: sampleRate),
            b1: bandPass(frequency: minHz * pow(ratio, 1.0 / 7.0), q: q, sampleRate: sampleRate),
            b2: bandPass(frequency: minHz * pow(ratio, 2.0 / 7.0), q: q, sampleRate: sampleRate),
            b3: bandPass(frequency: minHz * pow(ratio, 3.0 / 7.0), q: q, sampleRate: sampleRate),
            b4: bandPass(frequency: minHz * pow(ratio, 4.0 / 7.0), q: q, sampleRate: sampleRate),
            b5: bandPass(frequency: minHz * pow(ratio, 5.0 / 7.0), q: q, sampleRate: sampleRate),
            b6: bandPass(frequency: minHz * pow(ratio, 6.0 / 7.0), q: q, sampleRate: sampleRate),
            b7: bandPass(frequency: minHz * pow(ratio, 7.0 / 7.0), q: q, sampleRate: sampleRate)
        )
    }
}

/// Realtime-safe mono Texture & Character FX processor covering:
/// - #3 Asymmetric Growl / Overdrive + Tone Tilt
/// - #5 8-Band Channel Vocoder / Pitch-Locked Robotizer
/// - #4 Phase-Continuous Sine Ring Modulator
/// - #6 Bitcrusher & Sample-Rate Decimator
/// - #7 Quadrature Dual-LFO Chorus / Micro-Doubler
public final class VoiceTextureProcessor {

    private static let vocoderBands = VocoderCoefficientBank.bandCount
    private static let defaultNoiseSeed: UInt32 = 0x9E37_79B9

    private var params: VoiceTextureParameters = .neutral

    // Drive tilt biquad DF2T state
    private var driveLowZ1: Double = 0.0
    private var driveLowZ2: Double = 0.0
    private var driveHighZ1: Double = 0.0
    private var driveHighZ2: Double = 0.0

    // Preallocated vocoder filter coefficients & state (no Swift Array COW on IO thread)
    private let analysisCoeffs: UnsafeMutablePointer<BiquadCoefficients>
    private let synthesisCoeffs: UnsafeMutablePointer<BiquadCoefficients>
    /// 2 Doubles (`z1`, `z2`) per band for analysis and synthesis banks.
    private let analysisState: UnsafeMutablePointer<Double>
    private let synthesisState: UnsafeMutablePointer<Double>
    /// Per-band fast/release envelope and ripple-smoothed envelope.
    private let vocoderRawEnv: UnsafeMutablePointer<Float>
    private let vocoderSmoothEnv: UnsafeMutablePointer<Float>
    private var robotPhase: Double = 0.0
    private var prevRobotSaw: Float = 0.0
    private var noiseSeed: UInt32 = VoiceTextureProcessor.defaultNoiseSeed

    // Ring modulator phase
    private var ringPhase: Double = 0.0

    // Bitcrusher sample-and-hold state
    private var crusherCounter: Int = 0
    private var crusherHeldSample: Float = 0.0

    // Chorus preallocated power-of-two circular delay buffer
    private let chorusCapacity: Int
    private let chorusMask: Int
    private let chorusBuffer: UnsafeMutablePointer<Float>
    private var chorusWriteIndex: Int = 0
    private var chorusPhase: Double = 0.0

    public init(maxSampleRate: Double = 96_000) {
        let clampedMaxSR = (maxSampleRate.isFinite && maxSampleRate >= 8_000.0)
            ? min(maxSampleRate, 192_000.0)
            : 96_000.0
        // At least 4096 floats, and >= 45 ms at maxSampleRate (covers 12 ms + 7.5 ms with margin).
        let requiredSamples = max(4_096, Int(ceil(clampedMaxSR * 0.045)))
        var pow2 = 4_096
        while pow2 < requiredSamples {
            pow2 <<= 1
        }
        chorusCapacity = pow2
        chorusMask = pow2 - 1
        chorusBuffer = .allocate(capacity: pow2)
        chorusBuffer.initialize(repeating: 0.0, count: pow2)

        let bands = Self.vocoderBands
        analysisCoeffs = .allocate(capacity: bands)
        analysisCoeffs.initialize(repeating: .identity, count: bands)
        synthesisCoeffs = .allocate(capacity: bands)
        synthesisCoeffs.initialize(repeating: .identity, count: bands)
        analysisState = .allocate(capacity: bands * 2)
        analysisState.initialize(repeating: 0.0, count: bands * 2)
        synthesisState = .allocate(capacity: bands * 2)
        synthesisState.initialize(repeating: 0.0, count: bands * 2)
        vocoderRawEnv = .allocate(capacity: bands)
        vocoderRawEnv.initialize(repeating: 0.0, count: bands)
        vocoderSmoothEnv = .allocate(capacity: bands)
        vocoderSmoothEnv.initialize(repeating: 0.0, count: bands)

        syncVocoderCoefficients(from: params)
    }

    deinit {
        chorusBuffer.deallocate()
        analysisCoeffs.deallocate()
        synthesisCoeffs.deallocate()
        analysisState.deallocate()
        synthesisState.deallocate()
        vocoderRawEnv.deallocate()
        vocoderSmoothEnv.deallocate()
    }

    /// Updates active DSP parameters with zero allocations or locks.
    public func applyParameters(_ newParams: VoiceTextureParameters) {
        if !params.driveEnabled && newParams.driveEnabled {
            clearDriveState()
        }
        if !params.robotizeEnabled && newParams.robotizeEnabled {
            clearVocoderState()
        }
        if !params.crusherEnabled && newParams.crusherEnabled {
            crusherCounter = 0
            crusherHeldSample = 0.0
        }
        if !params.chorusEnabled && newParams.chorusEnabled {
            chorusBuffer.update(repeating: 0.0, count: chorusCapacity)
            chorusWriteIndex = 0
            chorusPhase = 0.0
        }
        params = newParams
        syncVocoderCoefficients(from: newParams)
    }

    /// Clears all internal filter, oscillator, sample-and-hold, and delay state (RT-safe).
    public func resetState() {
        clearDriveState()
        clearVocoderState()
        ringPhase = 0.0
        crusherCounter = 0
        crusherHeldSample = 0.0
        chorusBuffer.update(repeating: 0.0, count: chorusCapacity)
        chorusWriteIndex = 0
        chorusPhase = 0.0
    }

    /// Processes `buffer[0..<frameCount]` in place. Bit-exact pass-through when all stages are off.
    public func processMono(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        guard frameCount > 0, params.isActive else { return }

        if params.driveEnabled {
            processDrive(buffer, frameCount: frameCount)
        }
        if params.robotizeEnabled {
            processVocoder(buffer, frameCount: frameCount)
        }
        if params.ringModEnabled {
            processRingMod(buffer, frameCount: frameCount)
        }
        if params.crusherEnabled {
            processCrusher(buffer, frameCount: frameCount)
        }
        if params.chorusEnabled {
            processChorus(buffer, frameCount: frameCount)
        }
    }

    // MARK: - Stage Helpers

    private func syncVocoderCoefficients(from source: VoiceTextureParameters) {
        for band in 0..<Self.vocoderBands {
            analysisCoeffs[band] = source.vocoderAnalysisBands.band(band)
            synthesisCoeffs[band] = source.vocoderSynthesisBands.band(band)
        }
    }

    private func clearDriveState() {
        driveLowZ1 = 0.0
        driveLowZ2 = 0.0
        driveHighZ1 = 0.0
        driveHighZ2 = 0.0
    }

    private func clearVocoderState() {
        let bands = Self.vocoderBands
        analysisState.update(repeating: 0.0, count: bands * 2)
        synthesisState.update(repeating: 0.0, count: bands * 2)
        vocoderRawEnv.update(repeating: 0.0, count: bands)
        vocoderSmoothEnv.update(repeating: 0.0, count: bands)
        robotPhase = 0.0
        prevRobotSaw = 0.0
        noiseSeed = Self.defaultNoiseSeed
    }

    private func processDrive(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let gain = params.driveGain
        let bias = params.driveAsymBias
        let biasOffset = params.driveBiasOffset
        let makeup = params.driveMakeup
        let lowC = params.driveLowShelf
        let highC = params.driveHighShelf

        var lz1 = driveLowZ1
        var lz2 = driveLowZ2
        var hz1 = driveHighZ1
        var hz2 = driveHighZ2

        for i in 0..<frameCount {
            let raw = buffer[i]
            let x = raw.isFinite ? Double(raw) : 0.0
            let shaped = (tanh(gain * x + bias) - biasOffset) * makeup

            let lowOut = lowC.b0 * shaped + lz1
            lz1 = lowC.b1 * shaped + lz2 - lowC.a1 * lowOut
            lz2 = lowC.b2 * shaped - lowC.a2 * lowOut

            let highOut = highC.b0 * lowOut + hz1
            hz1 = highC.b1 * lowOut + hz2 - highC.a1 * highOut
            hz2 = highC.b2 * lowOut - highC.a2 * highOut

            // Smooth ceiling keeps extreme drive + shelf boost bounded well below 1.5.
            let bounded = 1.32 * tanh(highOut / 1.32)
            buffer[i] = Float32(bounded)
        }

        driveLowZ1 = abs(lz1) < 1e-15 ? 0.0 : lz1
        driveLowZ2 = abs(lz2) < 1e-15 ? 0.0 : lz2
        driveHighZ1 = abs(hz1) < 1e-15 ? 0.0 : hz1
        driveHighZ2 = abs(hz2) < 1e-15 ? 0.0 : hz2
    }

    private func processVocoder(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let dt = params.robotPhaseIncrement
        let mix = params.robotMix
        let dryGain: Float = 1.0 - mix
        let att = params.vocoderAttackCoeff
        let rel = params.vocoderReleaseCoeff
        let smooth = params.vocoderSmoothCoeff

        for i in 0..<frameCount {
            let dry = buffer[i].isFinite ? buffer[i] : 0.0
            let x = Double(dry)

            // 1. 8-band vocal analysis + fast/release envelope tracking
            var consonantDetail: Float = 0.0
            for band in 0..<Self.vocoderBands {
                let c = analysisCoeffs[band]
                let base = band * 2
                let z1 = analysisState[base]
                let z2 = analysisState[base + 1]
                let y = c.b0 * x + z1
                analysisState[base] = c.b1 * x + z2 - c.a1 * y
                analysisState[base + 1] = c.b2 * x - c.a2 * y

                let yF = Float(y)
                if band >= 6 {
                    consonantDetail += yF
                }
                let rect = abs(yF)
                var rEnv = vocoderRawEnv[band]
                let coeff = rect > rEnv ? att : rel
                rEnv += coeff * (rect - rEnv)
                vocoderRawEnv[band] = rEnv

                var sEnv = vocoderSmoothEnv[band]
                sEnv += smooth * (rEnv - sEnv)
                vocoderSmoothEnv[band] = sEnv
            }

            // 2. Band-limited glottal pulse/sawtooth carrier + unvoiced consonant noise assist
            let carrier = nextVocoderExcitation(dt: dt)

            // 3. 8-band synthesis filterbank modulated by vocal envelopes + subtle HF consonant bypass
            var wetSum: Float = 0.0
            for band in 0..<Self.vocoderBands {
                let c = synthesisCoeffs[band]
                let base = band * 2
                let z1 = synthesisState[base]
                let z2 = synthesisState[base + 1]
                let y = c.b0 * carrier + z1
                synthesisState[base] = c.b1 * carrier + z2 - c.a1 * y
                synthesisState[base + 1] = c.b2 * carrier - c.a2 * y
                wetSum += Float(y) * vocoderSmoothEnv[band]
            }

            let shaped = wetSum * 5.2 + consonantDetail * 0.24
            let vocoded = Float(1.2 * tanh(Double(shaped) / 1.2))
            buffer[i] = dry * dryGain + vocoded * mix
        }

        flushVocoderDenormals()
    }

    @inline(__always)
    private func nextVocoderExcitation(dt: Double) -> Double {
        let p1 = robotPhase
        var p2 = p1 + 0.18
        if p2 >= 1.0 { p2 -= 1.0 }

        robotPhase += dt
        if robotPhase >= 1.0 { robotPhase -= 1.0 }

        let saw1 = Float((2.0 * p1 - 1.0) - Self.polyBlep(p1, dt: dt))
        let saw2 = Float((2.0 * p2 - 1.0) - Self.polyBlep(p2, dt: dt))
        let glottalPulse = saw1 - saw2
        let preEmphasized = saw1 - 0.92 * prevRobotSaw
        prevRobotSaw = saw1

        let pitched = 0.42 * saw1 + 0.45 * glottalPulse + 1.75 * preEmphasized

        // Inject a subtle unvoiced noise burst only when upper sibilant bands dominate.
        let loEnv = vocoderSmoothEnv[0] + vocoderSmoothEnv[1] + vocoderSmoothEnv[2] + vocoderSmoothEnv[3]
        let hiEnv = vocoderSmoothEnv[6] + vocoderSmoothEnv[7]
        var excitation = pitched
        if hiEnv > loEnv * 1.25 {
            let ratio = min((hiEnv - loEnv * 1.25) / (hiEnv + loEnv + 1e-5), 1.0)
            let noiseMix: Float = 0.26 * ratio
            excitation = pitched * (1.0 - noiseMix * 0.4) + nextWhiteNoise() * noiseMix
        }
        return Double(excitation)
    }

    @inline(__always)
    private static func polyBlep(_ t: Double, dt: Double) -> Double {
        guard dt > 0.0 else { return 0.0 }
        if t < dt {
            let u = t / dt
            return u + u - u * u - 1.0
        } else if t > 1.0 - dt {
            let u = (t - 1.0) / dt
            return u * u + u + u + 1.0
        }
        return 0.0
    }

    @inline(__always)
    private func nextWhiteNoise() -> Float {
        var s = noiseSeed
        s ^= s << 13
        s ^= s >> 17
        s ^= s << 5
        noiseSeed = s
        return Float(Int32(bitPattern: s)) * (1.0 / 2_147_483_648.0)
    }

    private func flushVocoderDenormals() {
        for idx in 0..<(Self.vocoderBands * 2) {
            if abs(analysisState[idx]) < 1e-15 { analysisState[idx] = 0.0 }
            if abs(synthesisState[idx]) < 1e-15 { synthesisState[idx] = 0.0 }
        }
        for band in 0..<Self.vocoderBands {
            if vocoderRawEnv[band] < 1e-15 { vocoderRawEnv[band] = 0.0 }
            if vocoderSmoothEnv[band] < 1e-15 { vocoderSmoothEnv[band] = 0.0 }
        }
    }

    private func processRingMod(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let phaseInc = params.ringModPhaseIncrement
        let mix = params.ringModMix
        let dryGain: Float = 1.0 - mix
        var phase = ringPhase

        for i in 0..<frameCount {
            let x = buffer[i].isFinite ? buffer[i] : 0.0
            let carrier = Float(sin(2.0 * .pi * phase))
            phase += phaseInc
            if phase >= 1.0 { phase -= 1.0 }
            buffer[i] = x * dryGain + (x * carrier) * mix
        }

        ringPhase = phase
    }

    private func processCrusher(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let factor = params.downsampleFactor
        let halfLevels = params.crusherHalfLevels
        let invHalfLevels = params.crusherInvHalfLevels
        let mix = params.crusherMix
        let dryGain: Float = 1.0 - mix
        var counter = crusherCounter
        var held = crusherHeldSample

        for i in 0..<frameCount {
            let x = buffer[i].isFinite ? buffer[i] : 0.0
            if counter >= factor {
                counter = 0
            }
            if counter == 0 {
                let clamped = min(max(x, -1.0), 1.0)
                held = (clamped * halfLevels).rounded() * invHalfLevels
            }
            counter += 1
            buffer[i] = x * dryGain + held * mix
        }

        crusherCounter = counter
        crusherHeldSample = held
    }

    private func processChorus(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let phaseInc = params.chorusPhaseIncrement
        let center = params.chorusCenterDelaySamples
        let excursion = params.chorusExcursionSamples
        let mix = params.chorusMix
        let dryGain: Float = 1.0 - mix
        let maxDelay = Double(chorusCapacity - 3)
        let mask = chorusMask
        let cap = chorusCapacity

        var writeIdx = chorusWriteIndex
        var phase = chorusPhase

        for i in 0..<frameCount {
            let x = buffer[i].isFinite ? buffer[i] : 0.0
            chorusBuffer[writeIdx] = x

            let angle = 2.0 * .pi * phase
            phase += phaseInc
            if phase >= 1.0 { phase -= 1.0 }

            let delay1 = min(max(center + excursion * sin(angle), 1.0), maxDelay)
            let delay2 = min(max(center + excursion * cos(angle), 1.0), maxDelay)

            let tap1 = readChorusTap(writeIdx: writeIdx, delay: delay1, capacity: cap, mask: mask)
            let tap2 = readChorusTap(writeIdx: writeIdx, delay: delay2, capacity: cap, mask: mask)
            let wet: Float = 0.5 * (tap1 + tap2)

            buffer[i] = x * dryGain + wet * mix
            writeIdx = (writeIdx + 1) & mask
        }

        chorusWriteIndex = writeIdx
        chorusPhase = phase
    }

    @inline(__always)
    private func readChorusTap(writeIdx: Int, delay: Double, capacity: Int, mask: Int) -> Float {
        let intDelay = Int(delay)
        let frac = Float(delay - Double(intDelay))
        let idxA = (writeIdx &+ capacity &- intDelay) & mask
        let idxB = (writeIdx &+ capacity &- intDelay &- 1) & mask
        let sA = chorusBuffer[idxA]
        let sB = chorusBuffer[idxB]
        return sA + frac * (sB - sA)
    }
}
