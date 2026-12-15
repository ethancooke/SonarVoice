import Foundation

/// Inline 4-comb specification so `VoiceSpaceParameters` remains a pure stack value
/// type with zero heap allocations or ARC reference counting on the audio thread.
public struct ReverbCombBankSpec: Equatable, Sendable {
    public static let combCount = 4

    public var length0: Int
    public var length1: Int
    public var length2: Int
    public var length3: Int

    public var feedback0: Float
    public var feedback1: Float
    public var feedback2: Float
    public var feedback3: Float

    @inline(__always)
    public func length(_ index: Int) -> Int {
        switch index {
        case 0: length0
        case 1: length1
        case 2: length2
        default: length3
        }
    }

    @inline(__always)
    public func feedback(_ index: Int) -> Float {
        switch index {
        case 0: feedback0
        case 1: feedback1
        case 2: feedback2
        default: feedback3
        }
    }
}

/// Precomputed realtime parameter snapshot for `VoiceSpaceProcessor` (#8 Reverb & #9 Delay).
/// Built off the audio thread via `make(from:sampleRate:)`.
public struct VoiceSpaceParameters: Equatable, Sendable {
    public let isActive: Bool

    // #9 Interpolated Slapback / Echo Delay
    public let delayEnabled: Bool
    public let targetDelaySamples: Double
    public let delaySlewCoeff: Double
    public let delayFeedback: Float
    public let delayMix: Float

    // #8 4-Style Space Reverb
    public let reverbEnabled: Bool
    public let reverbStyle: VoiceReverbStyle
    public let preDelaySamples: Int
    public let combs: ReverbCombBankSpec
    public let combLoopDamping: Float
    public let allpassLength0: Int
    public let allpassLength1: Int
    public let allpassGain: Float
    public let postToneDamping: Float
    public let dcBlockerPole: Float
    public let wetTrim: Float
    public let reverbMix: Float

    public static let neutral = VoiceSpaceParameters.make(from: .neutral, sampleRate: 48_000)

    /// Precomputes delay times, RT60-matched comb feedback gains, and style damping off the RT thread.
    public static func make(from settings: VoiceFXSettings, sampleRate: Double) -> VoiceSpaceParameters {
        let sr = (sampleRate.isFinite && sampleRate >= 8_000.0) ? min(sampleRate, 192_000.0) : 48_000.0

        let delayTimeMs = sanitize(settings.delayTimeMs, fallback: 110.0, min: 15.0, max: 600.0)
        let delayFeedback = Float(sanitize(settings.delayFeedback, fallback: 0.25, min: 0.0, max: 0.75))
        let delayMix = Float(sanitize(settings.delayMix, fallback: 0.18, min: 0.0, max: 0.65))
        let targetDelay = (delayTimeMs * 0.001) * sr
        let slewCoeff = Double(GainMath.smoothingCoefficient(timeConstant: 0.025, sampleRate: sr))

        let decay = sanitize(settings.reverbDecay, fallback: 0.65, min: 0.1, max: 0.95)
        let damping = sanitize(settings.reverbDamping, fallback: 0.65, min: 0.0, max: 1.0)
        let reverbMix = Float(sanitize(settings.reverbMix, fallback: 0.22, min: 0.0, max: 0.75))
        let profile = StyleProfile.forStyle(settings.reverbStyle, decay: decay, damping: damping)

        let srRatio = sr / 48_000.0
        let preDelay = max(1, Int((profile.preDelayMs * 0.001 * sr).rounded()))

        // Mutually prime base comb lengths at 48 kHz scaled by room size and sample rate.
        let c0 = max(16, Int((1_499.0 * srRatio * profile.combScale).rounded()))
        let c1 = max(19, Int((1_663.0 * srRatio * profile.combScale).rounded()))
        let c2 = max(23, Int((1_831.0 * srRatio * profile.combScale).rounded()))
        let c3 = max(29, Int((2_017.0 * srRatio * profile.combScale).rounded()))

        let combs = ReverbCombBankSpec(
            length0: c0,
            length1: c1,
            length2: c2,
            length3: c3,
            feedback0: rt60Feedback(lengthSamples: c0, sampleRate: sr, rt60: profile.rt60Seconds),
            feedback1: rt60Feedback(lengthSamples: c1, sampleRate: sr, rt60: profile.rt60Seconds),
            feedback2: rt60Feedback(lengthSamples: c2, sampleRate: sr, rt60: profile.rt60Seconds),
            feedback3: rt60Feedback(lengthSamples: c3, sampleRate: sr, rt60: profile.rt60Seconds)
        )

        let ap0 = max(11, Int((241.0 * srRatio * profile.allpassScale).rounded()))
        let ap1 = max(17, Int((557.0 * srRatio * profile.allpassScale).rounded()))

        return VoiceSpaceParameters(
            isActive: settings.delayEnabled || settings.reverbEnabled,
            delayEnabled: settings.delayEnabled,
            targetDelaySamples: targetDelay,
            delaySlewCoeff: slewCoeff,
            delayFeedback: delayFeedback,
            delayMix: delayMix,
            reverbEnabled: settings.reverbEnabled,
            reverbStyle: settings.reverbStyle,
            preDelaySamples: preDelay,
            combs: combs,
            combLoopDamping: profile.loopDamping,
            allpassLength0: ap0,
            allpassLength1: ap1,
            allpassGain: profile.allpassGain,
            postToneDamping: profile.postToneDamping,
            dcBlockerPole: profile.dcBlockerPole,
            wetTrim: profile.wetTrim,
            reverbMix: reverbMix
        )
    }

    private struct StyleProfile {
        let preDelayMs: Double
        let combScale: Double
        let allpassScale: Double
        let allpassGain: Float
        let rt60Seconds: Double
        let loopDamping: Float
        let postToneDamping: Float
        let dcBlockerPole: Float
        let wetTrim: Float

        static func forStyle(_ style: VoiceReverbStyle, decay: Double, damping: Double) -> StyleProfile {
            switch style {
            case .cavern:
                // Long dark stone cavern with extra high-frequency absorption.
                return StyleProfile(
                    preDelayMs: 22.0,
                    combScale: 1.35,
                    allpassScale: 1.05,
                    allpassGain: 0.54,
                    rt60Seconds: 0.90 + 3.00 * decay,
                    loopDamping: Float(min(0.93, 0.64 + 0.28 * damping)),
                    postToneDamping: Float(min(0.84, 0.54 + 0.26 * damping)),
                    dcBlockerPole: 0.993,
                    wetTrim: 1.15
                )
            case .cathedral:
                // Wide lush hall with smooth, open diffusion.
                return StyleProfile(
                    preDelayMs: 15.0,
                    combScale: 1.16,
                    allpassScale: 1.00,
                    allpassGain: 0.56,
                    rt60Seconds: 0.75 + 2.55 * decay,
                    loopDamping: Float(0.20 + 0.52 * damping),
                    postToneDamping: Float(0.12 + 0.26 * damping),
                    dcBlockerPole: 0.990,
                    wetTrim: 0.95
                )
            case .metalHelmet:
                // Short resonant bright metallic enclosure reflections.
                return StyleProfile(
                    preDelayMs: 1.2,
                    combScale: 0.26,
                    allpassScale: 0.52,
                    allpassGain: 0.62,
                    rt60Seconds: 0.16 + 0.52 * decay,
                    loopDamping: Float(0.02 + 0.20 * damping),
                    postToneDamping: 0.0,
                    dcBlockerPole: 0.945,
                    wetTrim: 0.88
                )
            case .smallRoom:
                // Tight ambient vocal booth.
                return StyleProfile(
                    preDelayMs: 4.0,
                    combScale: 0.50,
                    allpassScale: 0.72,
                    allpassGain: 0.50,
                    rt60Seconds: 0.12 + 0.36 * decay,
                    loopDamping: Float(0.28 + 0.46 * damping),
                    postToneDamping: Float(0.16 + 0.24 * damping),
                    dcBlockerPole: 0.985,
                    wetTrim: 0.92
                )
            }
        }
    }

    private static func rt60Feedback(lengthSamples: Int, sampleRate: Double, rt60: Double) -> Float {
        let tau = Double(lengthSamples) / sampleRate
        let gain = pow(10.0, -3.0 * tau / max(rt60, 0.05))
        return Float(Swift.min(Swift.max(gain, 0.10), 0.935))
    }

    private static func sanitize(_ value: Double, fallback: Double, min lo: Double, max hi: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, lo), hi)
    }
}

/// Realtime-safe mono Space & Environment FX processor covering:
/// - #9 Smoothly Slewed Linearly-Interpolated Slapback / Echo Delay
/// - #8 4-Style Moorer/Schroeder Space Reverb (4 parallel damped combs + 2 series allpass diffusers)
public final class VoiceSpaceProcessor {

    private static let combCount = ReverbCombBankSpec.combCount
    private static let allpassCount = 2

    private var params: VoiceSpaceParameters = .neutral

    // #9 Echo delay preallocated power-of-two ring buffer (up to >= 1.0 s at maxSampleRate)
    private let echoCapacity: Int
    private let echoMask: Int
    private let echoBuffer: UnsafeMutablePointer<Float>
    private var echoWriteIndex: Int = 0
    private var currentDelaySamples: Double = 0.0
    private var delayTimeInitialized: Bool = false
    private var echoFeedbackFilter: Float = 0.0

    // #8 Reverb pre-delay buffer
    private let preDelayCapacity: Int
    private let preDelayBuffer: UnsafeMutablePointer<Float>
    private var preDelayIndex: Int = 0
    private var activePreDelayLength: Int = 1

    // #8 4 parallel damped feedback comb filters
    private let singleCombCapacity: Int
    private let combBuffer: UnsafeMutablePointer<Float>
    private let combIndex: UnsafeMutablePointer<Int>
    private let combLengths: UnsafeMutablePointer<Int>
    private let combFeedbacks: UnsafeMutablePointer<Float>
    private let combFilterStore: UnsafeMutablePointer<Float>

    // #8 2 series Schroeder allpass diffusers
    private let singleAllpassCapacity: Int
    private let allpassBuffer: UnsafeMutablePointer<Float>
    private let allpassIndex: UnsafeMutablePointer<Int>
    private let allpassLengths: UnsafeMutablePointer<Int>

    // #8 Post-reverb tone damping & DC blocker state
    private var reverbPostLP: Float = 0.0
    private var dcPrevIn: Float = 0.0
    private var dcPrevOut: Float = 0.0

    public init(maxSampleRate: Double = 96_000) {
        let clampedMaxSR = (maxSampleRate.isFinite && maxSampleRate >= 8_000.0)
            ? min(maxSampleRate, 192_000.0)
            : 96_000.0

        // Echo buffer: power of two covering >= 1.05 seconds at maxSampleRate.
        let requiredEcho = max(65_536, Int(ceil(clampedMaxSR * 1.05)))
        var echoPow2 = 65_536
        while echoPow2 < requiredEcho {
            echoPow2 <<= 1
        }
        echoCapacity = echoPow2
        echoMask = echoPow2 - 1
        echoBuffer = .allocate(capacity: echoPow2)
        echoBuffer.initialize(repeating: 0.0, count: echoPow2)

        preDelayCapacity = max(4_096, Int(ceil(clampedMaxSR * 0.065)))
        preDelayBuffer = .allocate(capacity: preDelayCapacity)
        preDelayBuffer.initialize(repeating: 0.0, count: preDelayCapacity)

        singleCombCapacity = max(8_192, Int(ceil(clampedMaxSR * 0.085)))
        let totalCombFloats = Self.combCount * singleCombCapacity
        combBuffer = .allocate(capacity: totalCombFloats)
        combBuffer.initialize(repeating: 0.0, count: totalCombFloats)
        combIndex = .allocate(capacity: Self.combCount)
        combIndex.initialize(repeating: 0, count: Self.combCount)
        combLengths = .allocate(capacity: Self.combCount)
        combLengths.initialize(repeating: 256, count: Self.combCount)
        combFeedbacks = .allocate(capacity: Self.combCount)
        combFeedbacks.initialize(repeating: 0.5, count: Self.combCount)
        combFilterStore = .allocate(capacity: Self.combCount)
        combFilterStore.initialize(repeating: 0.0, count: Self.combCount)

        singleAllpassCapacity = max(2_048, Int(ceil(clampedMaxSR * 0.025)))
        let totalAllpassFloats = Self.allpassCount * singleAllpassCapacity
        allpassBuffer = .allocate(capacity: totalAllpassFloats)
        allpassBuffer.initialize(repeating: 0.0, count: totalAllpassFloats)
        allpassIndex = .allocate(capacity: Self.allpassCount)
        allpassIndex.initialize(repeating: 0, count: Self.allpassCount)
        allpassLengths = .allocate(capacity: Self.allpassCount)
        allpassLengths.initialize(repeating: 128, count: Self.allpassCount)

        syncReverbTopology(from: params)
    }

    deinit {
        echoBuffer.deallocate()
        preDelayBuffer.deallocate()
        combBuffer.deallocate()
        combIndex.deallocate()
        combLengths.deallocate()
        combFeedbacks.deallocate()
        combFilterStore.deallocate()
        allpassBuffer.deallocate()
        allpassIndex.deallocate()
        allpassLengths.deallocate()
    }

    /// Updates active delay and reverb parameters without allocations or locks.
    public func applyParameters(_ newParams: VoiceSpaceParameters) {
        let clampedTarget = min(max(newParams.targetDelaySamples, 1.0), Double(echoCapacity - 4))
        if !delayTimeInitialized || (!params.delayEnabled && newParams.delayEnabled) {
            if !params.delayEnabled && newParams.delayEnabled {
                clearDelayState()
            }
            currentDelaySamples = clampedTarget
            delayTimeInitialized = true
        }
        if !params.reverbEnabled && newParams.reverbEnabled {
            clearReverbState()
        }
        params = newParams
        syncReverbTopology(from: newParams)
    }

    /// Clears echo delay line, pre-delay, comb filters, and allpass diffusers (RT-safe).
    public func resetState() {
        clearDelayState()
        delayTimeInitialized = false
        clearReverbState()
    }

    /// Processes `buffer[0..<frameCount]` in place (#9 Delay -> #8 Reverb).
    /// Bit-exact pass-through when both delay and reverb are disabled.
    public func processMono(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        guard frameCount > 0, params.isActive else { return }

        if params.delayEnabled {
            processDelay(buffer, frameCount: frameCount)
        }
        if params.reverbEnabled {
            processReverb(buffer, frameCount: frameCount)
        }
    }

    // MARK: - Internal Helpers

    private func syncReverbTopology(from source: VoiceSpaceParameters) {
        activePreDelayLength = min(max(source.preDelaySamples, 1), preDelayCapacity - 1)
        let maxComb = singleCombCapacity - 1
        for k in 0..<Self.combCount {
            combLengths[k] = min(max(source.combs.length(k), 1), maxComb)
            combFeedbacks[k] = source.combs.feedback(k)
        }
        let maxAP = singleAllpassCapacity - 1
        allpassLengths[0] = min(max(source.allpassLength0, 1), maxAP)
        allpassLengths[1] = min(max(source.allpassLength1, 1), maxAP)
    }

    private func clearDelayState() {
        echoBuffer.update(repeating: 0.0, count: echoCapacity)
        echoWriteIndex = 0
        echoFeedbackFilter = 0.0
    }

    private func clearReverbState() {
        preDelayBuffer.update(repeating: 0.0, count: preDelayCapacity)
        preDelayIndex = 0
        combBuffer.update(repeating: 0.0, count: Self.combCount * singleCombCapacity)
        combIndex.update(repeating: 0, count: Self.combCount)
        combFilterStore.update(repeating: 0.0, count: Self.combCount)
        allpassBuffer.update(repeating: 0.0, count: Self.allpassCount * singleAllpassCapacity)
        allpassIndex.update(repeating: 0, count: Self.allpassCount)
        reverbPostLP = 0.0
        dcPrevIn = 0.0
        dcPrevOut = 0.0
    }

    private func processDelay(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let maxDelay = Double(echoCapacity - 4)
        let targetDelay = min(max(params.targetDelaySamples, 1.0), maxDelay)
        let slew = params.delaySlewCoeff
        let feedback = params.delayFeedback
        let mix = params.delayMix
        let dryGain: Float = 1.0 - mix
        let cap = echoCapacity
        let mask = echoMask

        var delaySamples = delayTimeInitialized ? currentDelaySamples : targetDelay
        var writeIdx = echoWriteIndex
        var fbLP = echoFeedbackFilter

        for i in 0..<frameCount {
            let x = buffer[i].isFinite ? buffer[i] : 0.0
            delaySamples += slew * (targetDelay - delaySamples)
            let clampedD = min(max(delaySamples, 1.0), maxDelay)
            let intD = Int(clampedD)
            let frac = Float(clampedD - Double(intD))

            let idxA = (writeIdx &+ cap &- intD) & mask
            let idxB = (writeIdx &+ cap &- intD &- 1) & mask
            let sA = echoBuffer[idxA]
            let sB = echoBuffer[idxB]
            let delayed = sA + frac * (sB - sA)

            // Gentle HF warmth on multi-tap repeats while keeping the first slapback crisp.
            fbLP = delayed * 0.86 + fbLP * 0.14
            if abs(fbLP) < 1e-20 { fbLP = 0.0 }

            var writeSample = x + fbLP * feedback
            if abs(writeSample) > 1.8 {
                writeSample = Float(1.8 * tanh(Double(writeSample) / 1.8))
            } else if abs(writeSample) < 1e-20 {
                writeSample = 0.0
            }
            echoBuffer[writeIdx] = writeSample
            writeIdx = (writeIdx + 1) & mask

            buffer[i] = x * dryGain + delayed * mix
        }

        currentDelaySamples = delaySamples
        delayTimeInitialized = true
        echoWriteIndex = writeIdx
        echoFeedbackFilter = fbLP
    }

    private func processReverb(_ buffer: UnsafeMutablePointer<Float32>, frameCount: Int) {
        let damp = params.combLoopDamping
        let invDamp: Float = 1.0 - damp
        let apGain = params.allpassGain
        let postDamp = params.postToneDamping
        let invPostDamp: Float = 1.0 - postDamp
        let dcPole = params.dcBlockerPole
        let wetTrim = params.wetTrim
        let mix = params.reverbMix
        let dryGain: Float = 1.0 - 0.45 * mix
        let pdLen = activePreDelayLength

        for i in 0..<frameCount {
            let dry = buffer[i].isFinite ? buffer[i] : 0.0

            // 1. Pre-delay line
            if preDelayIndex >= pdLen { preDelayIndex = 0 }
            let preDelayed = preDelayBuffer[preDelayIndex]
            preDelayBuffer[preDelayIndex] = dry
            preDelayIndex += 1

            // 2. Four parallel damped feedback comb filters
            let combIn = preDelayed * 0.25
            var combSum: Float = 0.0
            for k in 0..<Self.combCount {
                combSum += stepComb(index: k, input: combIn, damp: damp, invDamp: invDamp)
            }

            // 3. Two series unity-gain Schroeder allpass diffusers
            let diff0 = stepAllpass(index: 0, input: combSum, gain: apGain)
            let diff1 = stepAllpass(index: 1, input: diff0, gain: apGain)

            // 4. DC/sub-rumble high-pass + style-dependent high-frequency tone damping
            var dcOut = diff1 - dcPrevIn + dcPole * dcPrevOut
            if abs(dcOut) < 1e-20 { dcOut = 0.0 }
            dcPrevIn = diff1
            dcPrevOut = dcOut

            reverbPostLP = dcOut * invPostDamp + reverbPostLP * postDamp
            if abs(reverbPostLP) < 1e-20 { reverbPostLP = 0.0 }

            let wet = reverbPostLP * wetTrim
            buffer[i] = dry * dryGain + wet * mix
        }
    }

    @inline(__always)
    private func stepComb(index k: Int, input: Float, damp: Float, invDamp: Float) -> Float {
        let len = combLengths[k]
        var idx = combIndex[k]
        if idx >= len { idx = 0 }

        let slot = k * singleCombCapacity + idx
        let output = combBuffer[slot]

        var store = output * invDamp + combFilterStore[k] * damp
        if abs(store) < 1e-20 { store = 0.0 }
        combFilterStore[k] = store

        var fbWrite = input + store * combFeedbacks[k]
        if abs(fbWrite) < 1e-20 { fbWrite = 0.0 }
        combBuffer[slot] = fbWrite

        idx += 1
        if idx >= len { idx = 0 }
        combIndex[k] = idx
        return output
    }

    @inline(__always)
    private func stepAllpass(index k: Int, input: Float, gain: Float) -> Float {
        let len = allpassLengths[k]
        var idx = allpassIndex[k]
        if idx >= len { idx = 0 }

        let slot = k * singleAllpassCapacity + idx
        let delayedW = allpassBuffer[slot]
        var w = input + gain * delayedW
        if abs(w) < 1e-20 { w = 0.0 }
        allpassBuffer[slot] = w

        idx += 1
        if idx >= len { idx = 0 }
        allpassIndex[k] = idx
        return delayedW - gain * w
    }
}
