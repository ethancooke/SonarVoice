import Accelerate
import Atomics
import Foundation

/// Precomputed non-realtime parameter bundle for `VoicePitchFormantShifter`
/// (#1 Real-Time Pitch + Independent Formant Shift, #2 Sub-Octave & Harmony Layering).
///
/// Pure value type containing only scalar parameters and normalized RBJ biquad
/// coefficients so copying onto the audio thread requires zero allocations or ARC.
public struct VoicePitchParameters: Equatable, Sendable {
    public var enabled: Bool
    public var sampleRate: Double
    public var mainRatio: Double
    public var subOctaveMix: Float
    public var harmonyRatio: Double
    public var harmonyMix: Float
    public var dryMix: Float
    public var formantShiftSemitones: Double
    public var effectiveFormantSemitones: Double
    public var hasFormantWarp: Bool
    public var formantStage1: BiquadCoefficients
    public var formantStage2: BiquadCoefficients
    public var formantStage3: BiquadCoefficients
    public var formantGainTrim: Float

    public static let disabled = VoicePitchParameters.make(from: .neutral, sampleRate: 48_000)

    /// Precomputes pitch ratios, voice mix gains, and 3-stage vocal-tract formant
    /// warp biquad coefficients (~500 Hz F1, ~1500 Hz F2, ~2600 Hz F3) off the IO thread.
    public static func make(from settings: VoiceFXSettings, sampleRate: Double) -> VoicePitchParameters {
        let safeRate = sanitizeSampleRate(sampleRate)
        let clamped = settings.clamped()

        let mainRatio = pow(2.0, clamped.pitchSemitones / 12.0)
        let harmonyRatio = pow(2.0, clamped.harmonySemitones / 12.0)

        // Partially counter-shift formants against pitchSemitones so formantShiftSemitones == 0
        // retains natural vocal-tract size while negative/positive shifts enlarge/shrink the throat.
        let rawEffective = clamped.formantShiftSemitones - 0.25 * clamped.pitchSemitones
        let effectiveFormant = min(max(rawEffective, -15.0), 15.0)
        let warpActive = abs(effectiveFormant) > 0.05

        let stages = makeFormantStages(effectiveSemitones: effectiveFormant, active: warpActive, sampleRate: safeRate)

        return VoicePitchParameters(
            enabled: clamped.pitchEnabled,
            sampleRate: safeRate,
            mainRatio: mainRatio,
            subOctaveMix: Float(clamped.subOctaveMix),
            harmonyRatio: harmonyRatio,
            harmonyMix: Float(clamped.harmonyMix),
            dryMix: Float(clamped.pitchDryMix),
            formantShiftSemitones: clamped.formantShiftSemitones,
            effectiveFormantSemitones: effectiveFormant,
            hasFormantWarp: warpActive,
            formantStage1: stages.s1,
            formantStage2: stages.s2,
            formantStage3: stages.s3,
            formantGainTrim: stages.trim
        )
    }

    private static func sanitizeSampleRate(_ sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate >= 8_000.0 else { return 48_000.0 }
        return min(sampleRate, 192_000.0)
    }

    private struct FormantStages {
        var s1: BiquadCoefficients
        var s2: BiquadCoefficients
        var s3: BiquadCoefficients
        var trim: Float
    }

    private static func makeFormantStages(
        effectiveSemitones: Double,
        active: Bool,
        sampleRate: Double
    ) -> FormantStages {
        guard active else {
            return FormantStages(s1: .identity, s2: .identity, s3: .identity, trim: 1.0)
        }

        let warpRatio = pow(2.0, effectiveSemitones / 12.0)
        let f1 = min(max(500.0 * warpRatio, 180.0), 1_200.0)
        let f2 = min(max(1_500.0 * warpRatio, 650.0), 3_800.0)
        let f3 = min(max(2_600.0 * warpRatio, 1_300.0), 6_500.0)

        let tiltDB = min(max(effectiveSemitones * 0.85, -10.0), 10.0)
        let peakDB = min(abs(effectiveSemitones) * 0.60, 7.0)

        let stage1: BiquadCoefficients
        let stage2: BiquadCoefficients
        let stage3: BiquadCoefficients

        if effectiveSemitones < 0 {
            // Deeper / larger vocal tract (dragon / titan): boost lowered F1 & F2 resonances,
            // attenuate upper tract brightness above shifted F3.
            stage1 = .peaking(frequency: f1, gainDB: peakDB, q: 1.45, sampleRate: sampleRate)
            stage2 = .peaking(frequency: f2, gainDB: peakDB * 0.85, q: 1.9, sampleRate: sampleRate)
            stage3 = .highShelf(frequency: max(f3, 1_500.0), gainDB: tiltDB, q: 0.8, sampleRate: sampleRate)
        } else {
            // Smaller vocal tract (sprite): thin out chest resonance below 550 Hz,
            // emphasize raised F2 & F3 vocal-tract resonances.
            stage1 = .lowShelf(frequency: 520.0, gainDB: -tiltDB, q: 0.75, sampleRate: sampleRate)
            stage2 = .peaking(frequency: f2, gainDB: peakDB, q: 1.85, sampleRate: sampleRate)
            stage3 = .highShelf(frequency: min(f3, sampleRate * 0.42), gainDB: tiltDB * 0.85, q: 0.85, sampleRate: sampleRate)
        }

        let trim = GainMath.linearGain(fromDB: -peakDB * 0.38)
        return FormantStages(s1: stage1, s2: stage2, s3: stage3, trim: trim)
    }
}

/// Realtime-safe monophonic pitch shifter, sub-octave/harmony layerer, pitch
/// tracker, and 3-stage vocal formant warper (#1 & #2).
///
/// Uses dual-head 180-degree Hann-windowed fractional-delay rotating grains with
/// 4-point Hermite cubic interpolation over a power-of-two circular buffer, adapting
/// grain span to an even multiple of the detected vocal period (`18...38 ms`) for
/// phase-coherent speech pitch shifting.
public final class VoicePitchFormantShifter {

    private static let bufferCapacity = 16_384
    private static let bufferMask = bufferCapacity - 1
    private static let decimatedCapacity = 512
    private static let nsdfCapacity = 256
    private static let maxLobes = 32
    private static let pitchUpdateInterval = 512

    private let delayBuffer: UnsafeMutablePointer<Float>
    private let decimatedScratch: UnsafeMutablePointer<Float>
    private let nsdfScratch: UnsafeMutablePointer<Float>
    private let lobeLags: UnsafeMutablePointer<Int>
    private let lobePeaks: UnsafeMutablePointer<Float>

    private let detectedPitchHzBits = ManagedAtomic<UInt32>(Float(0).bitPattern)

    private var params: VoicePitchParameters = .disabled
    private var writeIndex: Int = 0
    private var filledSamples: Int = 0
    private var framesSincePitchEstimate: Int = 0

    private var currentWindowSamples: Double = 1_248.0
    private var targetWindowSamples: Double = 1_248.0

    private var mainPhasor: Double = 0.0
    private var subPhasor: Double = 0.0
    private var harmonyPhasor: Double = 0.0

    // 3-stage DF2T formant filter state (z1, z2 per stage).
    private var f1z1: Double = 0.0
    private var f1z2: Double = 0.0
    private var f2z1: Double = 0.0
    private var f2z2: Double = 0.0
    private var f3z1: Double = 0.0
    private var f3z2: Double = 0.0

    public init(maxSampleRate: Double = 96_000) {
        _ = maxSampleRate // Capacity 16384 comfortably covers 8 kHz ... 192 kHz.
        delayBuffer = .allocate(capacity: Self.bufferCapacity)
        delayBuffer.initialize(repeating: 0, count: Self.bufferCapacity)

        decimatedScratch = .allocate(capacity: Self.decimatedCapacity)
        decimatedScratch.initialize(repeating: 0, count: Self.decimatedCapacity)

        nsdfScratch = .allocate(capacity: Self.nsdfCapacity)
        nsdfScratch.initialize(repeating: 0, count: Self.nsdfCapacity)

        lobeLags = .allocate(capacity: Self.maxLobes)
        lobeLags.initialize(repeating: 0, count: Self.maxLobes)

        lobePeaks = .allocate(capacity: Self.maxLobes)
        lobePeaks.initialize(repeating: 0, count: Self.maxLobes)
    }

    deinit {
        delayBuffer.deallocate()
        decimatedScratch.deallocate()
        nsdfScratch.deallocate()
        lobeLags.deallocate()
        lobePeaks.deallocate()
    }

    /// Updates precomputed parameters (RT-safe pure value copy).
    public func applyParameters(_ params: VoicePitchParameters) {
        let rateChanged = abs(params.sampleRate - self.params.sampleRate) > 1.0
        self.params = params
        if rateChanged {
            let defaultSpan = 0.026 * params.sampleRate
            currentWindowSamples = defaultSpan
            targetWindowSamples = defaultSpan
        }
    }

    /// Clears circular delay line, grain phases, biquad histories, and pitch telemetry (RT-safe).
    public func resetState() {
        delayBuffer.update(repeating: 0, count: Self.bufferCapacity)
        writeIndex = 0
        filledSamples = 0
        framesSincePitchEstimate = 0

        let defaultSpan = 0.026 * params.sampleRate
        currentWindowSamples = defaultSpan
        targetWindowSamples = defaultSpan

        mainPhasor = 0.0
        subPhasor = 0.0
        harmonyPhasor = 0.0

        f1z1 = 0.0
        f1z2 = 0.0
        f2z1 = 0.0
        f2z2 = 0.0
        f3z1 = 0.0
        f3z2 = 0.0

        detectedPitchHzBits.store(Float(0).bitPattern, ordering: .relaxed)
    }

    /// Latest estimated fundamental vocal pitch in Hz (`65...420 Hz`, or `0` when unvoiced/disabled).
    public func latestDetectedPitchHz() -> Float {
        Float(bitPattern: detectedPitchHzBits.load(ordering: .relaxed))
    }

    /// Processes a mono Float32 buffer in place on the realtime IO thread.
    /// Bit-exact pass-through when `!params.enabled`.
    public func processMono(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        guard params.enabled, frameCount > 0 else { return }

        let p = params
        let useShiftedMain = abs(p.mainRatio - 1.0) >= 1e-5
        let useSub = p.subOctaveMix > 0.0001
        let useHarmony = p.harmonyMix > 0.0001
        let useDry = p.dryMix > 0.0001
        let mixNorm: Float = 1.0 / (1.0 + 0.6 * (p.subOctaveMix + p.harmonyMix + p.dryMix))

        for i in 0..<frameCount {
            let rawIn = buffer[i]
            let x: Float = rawIn.isFinite ? rawIn : 0.0
            delayBuffer[writeIndex] = x

            currentWindowSamples += 0.004 * (targetWindowSamples - currentWindowSamples)

            let mainSample: Float = useShiftedMain
                ? readDualGrain(phasor: &mainPhasor, ratio: p.mainRatio, windowSamples: currentWindowSamples)
                : x
            let subSample: Float = useSub
                ? readDualGrain(phasor: &subPhasor, ratio: 0.5, windowSamples: currentWindowSamples)
                : 0.0
            let harmonySample: Float = useHarmony
                ? readDualGrain(phasor: &harmonyPhasor, ratio: p.harmonyRatio, windowSamples: currentWindowSamples)
                : 0.0

            var mixed = (mainSample + p.subOctaveMix * subSample + p.harmonyMix * harmonySample)
            if useDry {
                mixed += p.dryMix * x
            }
            mixed *= mixNorm

            if p.hasFormantWarp {
                mixed = processFormantWarp(mixed * p.formantGainTrim, params: p)
            }

            buffer[i] = mixed.isFinite ? mixed : 0.0

            writeIndex = (writeIndex + 1) & Self.bufferMask
            if filledSamples < Self.bufferCapacity {
                filledSamples += 1
            }
            framesSincePitchEstimate += 1
            if framesSincePitchEstimate >= Self.pitchUpdateInterval {
                framesSincePitchEstimate = 0
                updatePitchEstimate(sampleRate: p.sampleRate)
            }
        }

        flushDenormals()
    }

    // MARK: - Dual-Grain Fractional Delay Reader

    @inline(__always)
    private func readDualGrain(phasor: inout Double, ratio: Double, windowSamples: Double) -> Float {
        let minDelay = 4.0
        var pA = phasor
        var pB = pA + 0.5
        if pB >= 1.0 { pB -= 1.0 }

        let delayA = minDelay + pA * windowSamples
        let delayB = minDelay + pB * windowSamples

        let wA = Float(0.5 - 0.5 * cos(2.0 * .pi * pA))
        let wB: Float = 1.0 - wA

        let out = wA * readCubic(delay: delayA) + wB * readCubic(delay: delayB)

        pA += (1.0 - ratio) / windowSamples
        if pA >= 1.0 || pA < 0.0 {
            pA -= floor(pA)
            if pA >= 1.0 || pA < 0.0 { pA = 0.0 }
        }
        phasor = pA
        return out
    }

    @inline(__always)
    private func readCubic(delay: Double) -> Float {
        let rawPos = Double(writeIndex) - delay + Double(Self.bufferCapacity)
        let i0 = Int(floor(rawPos))
        let frac = Float(rawPos - Double(i0))

        let ym1 = delayBuffer[(i0 - 1) & Self.bufferMask]
        let y0 = delayBuffer[i0 & Self.bufferMask]
        let y1 = delayBuffer[(i0 + 1) & Self.bufferMask]
        let y2 = delayBuffer[(i0 + 2) & Self.bufferMask]

        let c1: Float = 0.5 * (y1 - ym1)
        let c2: Float = ym1 - 2.5 * y0 + 2.0 * y1 - 0.5 * y2
        let c3: Float = 0.5 * (y2 - ym1) + 1.5 * (y0 - y1)
        return ((c3 * frac + c2) * frac + c1) * frac + y0
    }

    // MARK: - 3-Stage DF2T Formant Warp

    @inline(__always)
    private func processFormantWarp(_ input: Float, params: VoicePitchParameters) -> Float {
        let s0 = Double(input)

        let c1 = params.formantStage1
        let y1 = c1.b0 * s0 + f1z1
        f1z1 = c1.b1 * s0 + f1z2 - c1.a1 * y1
        f1z2 = c1.b2 * s0 - c1.a2 * y1

        let c2 = params.formantStage2
        let y2 = c2.b0 * y1 + f2z1
        f2z1 = c2.b1 * y1 + f2z2 - c2.a1 * y2
        f2z2 = c2.b2 * y1 - c2.a2 * y2

        let c3 = params.formantStage3
        let y3 = c3.b0 * y2 + f3z1
        f3z1 = c3.b1 * y2 + f3z2 - c3.a1 * y3
        f3z2 = c3.b2 * y2 - c3.a2 * y3

        return Float(y3)
    }

    @inline(__always)
    private func flushDenormals() {
        if abs(f1z1) < 1e-15 { f1z1 = 0 }
        if abs(f1z2) < 1e-15 { f1z2 = 0 }
        if abs(f2z1) < 1e-15 { f2z1 = 0 }
        if abs(f2z2) < 1e-15 { f2z2 = 0 }
        if abs(f3z1) < 1e-15 { f3z1 = 0 }
        if abs(f3z2) < 1e-15 { f3z2 = 0 }
    }

    // MARK: - McLeod Normalized Square Difference Pitch Tracker (65...420 Hz)

    private func updatePitchEstimate(sampleRate: Double) {
        let decim = max(1, Int((sampleRate / 12_000.0).rounded()))
        let count = Self.decimatedCapacity
        let rawSpan = count * decim
        guard filledSamples >= rawSpan else { return }

        let decimatedRate = sampleRate / Double(decim)
        let invDecim = 1.0 / Float(decim)

        // Anti-aliased boxcar decimation over the most recent rawSpan written samples.
        let startRaw = writeIndex - rawSpan + Self.bufferCapacity
        var mean: Float = 0.0
        for k in 0..<count {
            var acc: Float = 0.0
            let base = startRaw + k * decim
            for tap in 0..<decim {
                acc += delayBuffer[(base + tap) & Self.bufferMask]
            }
            let val = acc * invDecim
            decimatedScratch[k] = val
            mean += val
        }
        mean /= Float(count)

        var totalEnergy: Float = 0.0
        for k in 0..<count {
            let centered = decimatedScratch[k] - mean
            decimatedScratch[k] = centered
            totalEnergy += centered * centered
        }

        // Gate out near-silence (< ~-75 dBFS).
        guard totalEnergy > Float(count) * 3e-8 else {
            detectedPitchHzBits.store(Float(0).bitPattern, ordering: .relaxed)
            return
        }

        let minLag = max(2, Int(floor(decimatedRate / 450.0)))
        let maxLag = min(Self.nsdfCapacity - 2, Int(ceil(decimatedRate / 58.0)))
        guard minLag < maxLag else { return }

        computeNSDF(count: count, maxLag: maxLag, totalEnergy: totalEnergy)
        guard let hz = selectFundamentalHz(minLag: minLag, maxLag: maxLag, decimatedRate: decimatedRate) else {
            return
        }

        detectedPitchHzBits.store(hz.bitPattern, ordering: .relaxed)

        // Adapt grain window to an even multiple (2*m) of the detected pitch period
        // within 18...38 ms so both 180-degree grain heads stay phase-aligned.
        let periodSamples = sampleRate / Double(hz)
        let m = max(1, Int((0.027 * sampleRate / (2.0 * periodSamples)).rounded()))
        let idealWindow = 2.0 * Double(m) * periodSamples
        let minWin = 0.018 * sampleRate
        let maxWin = 0.038 * sampleRate
        targetWindowSamples = min(max(idealWindow, minWin), maxWin)
    }

    private func computeNSDF(count: Int, maxLag: Int, totalEnergy: Float) {
        var m = 2.0 * totalEnergy
        nsdfScratch[0] = 1.0
        for tau in 1...maxLag {
            let head = decimatedScratch[tau - 1]
            let tail = decimatedScratch[count - tau]
            m -= (head * head + tail * tail)
            var acf: Float = 0.0
            vDSP_dotpr(
                decimatedScratch,
                1,
                decimatedScratch.advanced(by: tau),
                1,
                &acf,
                vDSP_Length(count - tau)
            )
            nsdfScratch[tau] = (2.0 * acf) / max(m, 1e-12)
        }
    }

    private func selectFundamentalHz(minLag: Int, maxLag: Int, decimatedRate: Double) -> Float? {
        var exitedZeroLobe = false
        var inPositiveLobe = false
        var bestLag = 0
        var bestVal: Float = -1.0
        var lobeCount = 0

        for tau in 1...maxLag {
            let v = nsdfScratch[tau]
            if !exitedZeroLobe {
                if v <= 0.0 { exitedZeroLobe = true }
                continue
            }
            if v > 0.0 {
                if !inPositiveLobe || v > bestVal {
                    inPositiveLobe = true
                    bestLag = tau
                    bestVal = v
                }
            } else if inPositiveLobe {
                if bestLag >= minLag, bestLag < maxLag, lobeCount < Self.maxLobes {
                    lobeLags[lobeCount] = bestLag
                    lobePeaks[lobeCount] = bestVal
                    lobeCount += 1
                }
                inPositiveLobe = false
                bestVal = -1.0
            }
        }

        if inPositiveLobe, bestLag >= minLag, bestLag < maxLag, lobeCount < Self.maxLobes {
            if nsdfScratch[bestLag] >= nsdfScratch[bestLag - 1],
               nsdfScratch[bestLag] >= nsdfScratch[bestLag + 1] {
                lobeLags[lobeCount] = bestLag
                lobePeaks[lobeCount] = bestVal
                lobeCount += 1
            }
        }

        guard lobeCount > 0 else { return nil }
        var globalPeak: Float = 0.0
        for i in 0..<lobeCount where lobePeaks[i] > globalPeak {
            globalPeak = lobePeaks[i]
        }
        guard globalPeak >= 0.45 else { return nil }

        let threshold = 0.85 * globalPeak
        var chosenLag = lobeLags[0]
        for i in 0..<lobeCount where lobePeaks[i] >= threshold {
            chosenLag = lobeLags[i]
            break
        }

        let y1 = nsdfScratch[chosenLag - 1]
        let y2 = nsdfScratch[chosenLag]
        let y3 = nsdfScratch[chosenLag + 1]
        let denom = y1 - 2.0 * y2 + y3
        let delta = abs(denom) > 1e-9 ? 0.5 * (y1 - y3) / denom : 0.0
        let refinedLag = Float(chosenLag) + min(max(delta, -0.5), 0.5)
        let hz = Float(decimatedRate) / max(refinedLag, 1.0)
        guard hz >= 65.0, hz <= 420.0 else { return nil }
        return hz
    }
}
