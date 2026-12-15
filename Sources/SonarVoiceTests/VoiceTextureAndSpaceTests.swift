import XCTest
@testable import SonarVoice

final class VoiceTextureAndSpaceTests: XCTestCase {

    private let sampleRate: Double = 48_000.0

    // MARK: - Disabled Bit-Exact Pass-Through

    func testDisabledProcessorsAreBitExactPassThrough() {
        let frameCount = 512
        var original = [Float32](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            if i == 0 {
                original[i] = -0.0
            } else if i == 1 {
                original[i] = Float32.leastNormalMagnitude
            } else {
                original[i] = Float32(sin(2.0 * .pi * 275.0 * Double(i) / sampleRate) * 0.73)
            }
        }

        let texture = VoiceTextureProcessor(maxSampleRate: 96_000)
        texture.applyParameters(.make(from: .neutral, sampleRate: sampleRate))
        var texBuf = original
        texBuf.withUnsafeMutableBufferPointer { ptr in
            texture.processMono(ptr.baseAddress!, frameCount: frameCount)
        }
        for i in 0..<frameCount {
            XCTAssertEqual(
                texBuf[i].bitPattern,
                original[i].bitPattern,
                "VoiceTextureProcessor modified frame \(i) while disabled"
            )
        }

        let space = VoiceSpaceProcessor(maxSampleRate: 96_000)
        space.applyParameters(.make(from: .neutral, sampleRate: sampleRate))
        var spaceBuf = original
        spaceBuf.withUnsafeMutableBufferPointer { ptr in
            space.processMono(ptr.baseAddress!, frameCount: frameCount)
        }
        for i in 0..<frameCount {
            XCTAssertEqual(
                spaceBuf[i].bitPattern,
                original[i].bitPattern,
                "VoiceSpaceProcessor modified frame \(i) while disabled"
            )
        }
    }

    // MARK: - #3 Growl / Overdrive + Tone Tilt

    func testGrowlOverdriveGeneratesHarmonicsAndStaysBoundedAcrossExtremes() {
        let frameCount = 4_800
        let f0 = 220.0
        let input = makeSine(frequency: f0, amplitude: 0.55, count: frameCount)

        var drivenSettings = VoiceFXSettings.neutral
        drivenSettings.driveEnabled = true
        drivenSettings.driveAmount = 0.78
        drivenSettings.driveTone = 0.0

        let processor = VoiceTextureProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: drivenSettings, sampleRate: sampleRate))

        var output = input
        output.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: frameCount)
        }

        let analysisSlice = Array(output.suffix(2_400))
        let drySlice = Array(input.suffix(2_400))
        let dryHarmonics = dftMagnitude(drySlice, frequency: f0 * 2.0) + dftMagnitude(drySlice, frequency: f0 * 3.0)
        let wetH2 = dftMagnitude(analysisSlice, frequency: f0 * 2.0)
        let wetH3 = dftMagnitude(analysisSlice, frequency: f0 * 3.0)

        XCTAssertGreaterThan(wetH2, 0.015, "Asymmetric growl waveshaper should add even 2nd harmonic")
        XCTAssertGreaterThan(wetH3, 0.05, "Soft saturation should add strong 3rd harmonic")
        XCTAssertGreaterThan(wetH2 + wetH3, dryHarmonics + 0.08)

        // Verify tone tilt dark (-1) vs bright (+1) spectral balance and boundedness across extremes.
        var darkRatio = 0.0
        var brightRatio = 0.0
        for amount in [0.0, 0.5, 1.0] {
            for tone in [-1.0, 0.0, 1.0] {
                var s = VoiceFXSettings.neutral
                s.driveEnabled = true
                s.driveAmount = amount
                s.driveTone = tone
                processor.resetState()
                processor.applyParameters(.make(from: s, sampleRate: sampleRate))

                var hot = makeSine(frequency: 300.0, amplitude: 1.2, count: 2_400)
                hot.withUnsafeMutableBufferPointer { ptr in
                    processor.processMono(ptr.baseAddress!, frameCount: 2_400)
                }
                for sample in hot {
                    XCTAssertTrue(sample.isFinite, "Non-finite sample at amount=\(amount), tone=\(tone)")
                    XCTAssertLessThanOrEqual(abs(sample), 1.5, "Drive exceeded bound 1.5")
                }

                if amount == 1.0 && tone == -1.0 {
                    darkRatio = highToLowHarmonicRatio(Array(hot.suffix(1_600)), f0: 300.0)
                } else if amount == 1.0 && tone == 1.0 {
                    brightRatio = highToLowHarmonicRatio(Array(hot.suffix(1_600)), f0: 300.0)
                }
            }
        }
        XCTAssertGreaterThan(brightRatio, darkRatio * 2.0, "Bright driveTone (+1) must boost upper harmonics vs dark (-1)")
    }

    // MARK: - #4 Ring Modulator

    func testRingModulatorProducesBalancedSidebands() {
        let frameCount = 4_800
        let voiceHz = 420.0
        let ringHz = 110.0

        var settings = VoiceFXSettings.neutral
        settings.ringModEnabled = true
        settings.ringModFrequencyHz = ringHz
        settings.ringModMix = 1.0

        let processor = VoiceTextureProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

        var buffer = makeSine(frequency: voiceHz, amplitude: 0.8, count: frameCount)
        buffer.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: frameCount)
        }

        let steady = Array(buffer.suffix(2_400))
        let lowerSideband = dftMagnitude(steady, frequency: voiceHz - ringHz)
        let upperSideband = dftMagnitude(steady, frequency: voiceHz + ringHz)
        let suppressedVoice = dftMagnitude(steady, frequency: voiceHz)
        let suppressedCarrier = dftMagnitude(steady, frequency: ringHz)

        XCTAssertGreaterThan(lowerSideband, 0.30, "Expected strong lower sideband at f_voice - f_ring")
        XCTAssertGreaterThan(upperSideband, 0.30, "Expected strong upper sideband at f_voice + f_ring")
        XCTAssertLessThan(suppressedVoice, 0.02, "Original voice fundamental should cancel at 100% ring mod mix")
        XCTAssertLessThan(suppressedCarrier, 0.02, "Ring carrier should not leak at 100% ring mod mix")
    }

    // MARK: - #5 8-Band Channel Vocoder / Robotize

    func testVocoderRobotizerLocksOutputFundamentalToRobotFrequency() {
        let frameCount = 24_000 // 0.5 s at 48 kHz
        let inputFundamentalHz = 245.0
        let targetRobotHz = 110.0

        var input = [Float32](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let t = Double(i) / sampleRate
            // Amplitude-modulated voiced harmonic complex at 245 Hz (distinct from 110 Hz carrier).
            let syllableEnv = 0.65 + 0.35 * sin(2.0 * .pi * 3.0 * t)
            let harmonicVoice = 0.55 * sin(2.0 * .pi * inputFundamentalHz * t)
                + 0.35 * sin(2.0 * .pi * (inputFundamentalHz * 2.0) * t)
                + 0.25 * sin(2.0 * .pi * (inputFundamentalHz * 3.0) * t)
                + 0.18 * sin(2.0 * .pi * (inputFundamentalHz * 5.0) * t)
            input[i] = Float32(syllableEnv * harmonicVoice)
        }

        var settings = VoiceFXSettings.neutral
        settings.robotizeEnabled = true
        settings.robotFrequencyHz = targetRobotHz
        settings.robotMix = 1.0

        let processor = VoiceTextureProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

        var output = input
        output.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: frameCount)
        }

        for sample in output {
            XCTAssertTrue(sample.isFinite)
        }

        let steady = Array(output.suffix(12_000))
        let detectedHz = estimateFundamentalAutocorrelation(steady, minHz: 75.0, maxHz: 310.0)
        XCTAssertEqual(
            detectedHz,
            targetRobotHz,
            accuracy: 2.5,
            "Vocoder output fundamental (\(detectedHz) Hz) should lock to robotFrequencyHz (\(targetRobotHz) Hz)"
        )

        var robotCombEnergy = 0.0
        for h in 1...6 {
            let mag = dftMagnitude(steady, frequency: targetRobotHz * Double(h))
            robotCombEnergy += mag * mag
        }
        let oldPitchEnergy = pow(dftMagnitude(steady, frequency: inputFundamentalHz), 2.0)
            + pow(dftMagnitude(steady, frequency: inputFundamentalHz * 2.0), 2.0)

        XCTAssertGreaterThan(
            robotCombEnergy,
            oldPitchEnergy * 6.0,
            "Vocoder output spectrum must concentrate at harmonics of robotFrequencyHz rather than input fundamental"
        )
    }

    // MARK: - #6 Bitcrusher & Sample-Rate Decimator

    func testBitcrusherQuantizesLevelsAndHoldsDownsampledFrames() {
        let frameCount = 400
        let factor = 5
        let bitDepth = 4.0 // halfLevels = 2^(4-1) = 8 -> uniform step 0.125

        var settings = VoiceFXSettings.neutral
        settings.crusherEnabled = true
        settings.bitDepth = bitDepth
        settings.downsampleFactor = factor
        settings.crusherMix = 1.0

        let processor = VoiceTextureProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

        var buffer = [Float32](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            buffer[i] = Float32(sin(2.0 * .pi * 2.0 * Double(i) / Double(frameCount)) * 0.95)
        }

        buffer.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: frameCount)
        }

        var distinctSteps = Set<Int>()
        let groupCount = frameCount / factor
        for g in 0..<groupCount {
            let baseIdx = g * factor
            let latched = buffer[baseIdx]

            // Every sample in the hold group must equal the latched sample.
            for offset in 1..<factor {
                XCTAssertEqual(
                    buffer[baseIdx + offset],
                    latched,
                    "Sample-and-hold must repeat latched value across \(factor) frames"
                )
            }

            // Every sample must fall on an exact 1/8th quantization step.
            let scaled = Double(latched) * 8.0
            XCTAssertEqual(scaled, scaled.rounded(), accuracy: 1e-5)
            distinctSteps.insert(Int(scaled.rounded()))
        }

        XCTAssertGreaterThan(distinctSteps.count, 8, "4-bit sine sweep should visit multiple discrete step levels")
    }

    // MARK: - #7 Dual-LFO Chorus / Micro-Doubler

    func testChorusProducesSmoothTimeVaryingDoublingWithoutClicksOrNaNs() {
        let totalFrames = 48_000
        let chunkSize = 256

        var settings = VoiceFXSettings.neutral
        settings.chorusEnabled = true
        settings.chorusRateHz = 1.6
        settings.chorusDepthMs = 8.0
        settings.chorusMix = 0.55

        let processor = VoiceTextureProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

        let input = makeSine(frequency: 360.0, amplitude: 0.6, count: totalFrames)
        var output = input

        output.withUnsafeMutableBufferPointer { ptr in
            var offset = 0
            while offset < totalFrames {
                let n = min(chunkSize, totalFrames - offset)
                processor.processMono(ptr.baseAddress!.advanced(by: offset), frameCount: n)
                offset += n
            }
        }

        // Skip initial buffer fill transient (first 25 ms = 1200 samples), then verify smoothness & LFO modulation.
        var maxStep: Float = 0.0
        for i in 1_201..<totalFrames {
            XCTAssertTrue(output[i].isFinite)
            let diff = abs(output[i] - output[i - 1])
            if diff > maxStep { maxStep = diff }
        }
        XCTAssertLessThan(maxStep, 0.12, "Chorus interpolation produced an unexpected click discontinuity")

        // Measure windowed RMS across 8 slices after fill; comb interference from LFO sweep must vary RMS over time.
        var windowRMS: [Double] = []
        let sliceLen = 4_000
        for w in 0..<8 {
            let start = 2_000 + w * sliceLen
            windowRMS.append(rms(Array(output[start..<(start + sliceLen)])))
        }
        let minRMS = windowRMS.min() ?? 0.0
        let maxRMS = windowRMS.max() ?? 0.0
        XCTAssertGreaterThan(minRMS, 0.15)
        XCTAssertGreaterThan(maxRMS - minRMS, 0.015, "Dual-LFO chorus should produce time-varying micro-doubling")
    }

    // MARK: - #8 4-Style Space Reverb & #9 Interpolated Slapback Delay

    func testAllReverbStylesDecayCleanlyAndCavernDampsHighsMoreThanMetalHelmet() {
        let totalFrames = 48_000 // 1.0 s
        let burstFrames = 1_200  // 25 ms broadband voiced+noise burst

        var cavHighRatio = 0.0
        var helmetHighRatio = 0.0

        for style in VoiceReverbStyle.allCases {
            var settings = VoiceFXSettings.neutral
            settings.reverbEnabled = true
            settings.reverbStyle = style
            settings.reverbDecay = 0.72
            settings.reverbDamping = 0.55
            settings.reverbMix = 0.75

            let processor = VoiceSpaceProcessor(maxSampleRate: 96_000)
            processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

            var buffer = makeBroadbandBurst(burstFrames: burstFrames, totalFrames: totalFrames)
            buffer.withUnsafeMutableBufferPointer { ptr in
                processor.processMono(ptr.baseAddress!, frameCount: totalFrames)
            }

            for sample in buffer {
                XCTAssertTrue(sample.isFinite, "Reverb style \(style) produced non-finite sample")
            }

            // Early tail (60...180 ms) vs late tail (450...700 ms) must show clear reverberant energy that decays.
            let earlyTail = Array(buffer[2_880..<8_640])
            let lateTail = Array(buffer[21_600..<33_600])
            let earlyRMS = rms(earlyTail)
            let lateRMS = rms(lateTail)

            XCTAssertGreaterThan(earlyRMS, 0.003, "Style \(style) failed to produce an audible reverb tail")
            XCTAssertLessThan(lateRMS, earlyRMS * 0.75, "Style \(style) reverb tail did not decay over time")

            let tailSlice = Array(buffer[2_400..<14_400])
            let hfRatio = tailHighFrequencyRatio(tailSlice)
            if style == .cavern {
                cavHighRatio = hfRatio
            } else if style == .metalHelmet {
                helmetHighRatio = hfRatio
            }
        }

        XCTAssertGreaterThan(
            helmetHighRatio,
            cavHighRatio * 2.5,
            "Cavern (\(cavHighRatio)) must damp high frequencies significantly more strongly than Metal Helmet (\(helmetHighRatio))"
        )
    }

    func testDelayProducesDistinctEchoPeakAndSlewsWithoutClicks() {
        let totalFrames = 16_000
        let delayMs = 125.0 // 6000 samples at 48 kHz
        let expectedEchoIdx = Int((delayMs * 0.001 * sampleRate).rounded())

        var settings = VoiceFXSettings.neutral
        settings.delayEnabled = true
        settings.delayTimeMs = delayMs
        settings.delayFeedback = 0.35
        settings.delayMix = 0.50

        let processor = VoiceSpaceProcessor(maxSampleRate: 96_000)
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))

        var impulse = [Float32](repeating: 0, count: totalFrames)
        impulse[0] = 1.0
        impulse.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: totalFrames)
        }

        // Dry peak at 0, silence in between, distinct primary echo at ~6000, secondary feedback echo at ~12000.
        XCTAssertEqual(impulse[0], 0.5, accuracy: 1e-4)
        let midSilencePeak = impulse[100..<(expectedEchoIdx - 20)].map { abs($0) }.max() ?? 1.0
        XCTAssertLessThan(midSilencePeak, 1e-5)

        let echo1Window = impulse[(expectedEchoIdx - 3)...(expectedEchoIdx + 3)]
        let echo1Peak = echo1Window.map { abs($0) }.max() ?? 0.0
        XCTAssertGreaterThan(echo1Peak, 0.45, "Expected primary echo peak near \(expectedEchoIdx) samples")

        let echo2Idx = expectedEchoIdx * 2
        let echo2Window = impulse[(echo2Idx - 4)...(echo2Idx + 4)]
        let echo2Peak = echo2Window.map { abs($0) }.max() ?? 0.0
        XCTAssertGreaterThan(echo2Peak, 0.12, "Expected secondary feedback echo peak near \(echo2Idx) samples")
        XCTAssertLessThan(echo2Peak, echo1Peak)

        // Verify live delay-time modulation slews smoothly without clicks.
        processor.resetState()
        processor.applyParameters(.make(from: settings, sampleRate: sampleRate))
        var cont = makeSine(frequency: 280.0, amplitude: 0.5, count: 9_600)
        cont.withUnsafeMutableBufferPointer { ptr in
            processor.processMono(ptr.baseAddress!, frameCount: 4_800)
            settings.delayTimeMs = 195.0
            processor.applyParameters(.make(from: settings, sampleRate: sampleRate))
            processor.processMono(ptr.baseAddress!.advanced(by: 4_800), frameCount: 4_800)
        }
        for i in 1..<cont.count {
            XCTAssertTrue(cont[i].isFinite)
            XCTAssertLessThan(abs(cont[i] - cont[i - 1]), 0.25, "Delay time change caused click at sample \(i)")
        }
    }

    // MARK: - Signal Analysis Helpers

    private func makeSine(frequency: Double, amplitude: Double, count: Int) -> [Float32] {
        var out = [Float32](repeating: 0, count: count)
        for i in 0..<count {
            out[i] = Float32(sin(2.0 * .pi * frequency * Double(i) / sampleRate) * amplitude)
        }
        return out
    }

    private func makeBroadbandBurst(burstFrames: Int, totalFrames: Int) -> [Float32] {
        var out = [Float32](repeating: 0, count: totalFrames)
        var seed: UInt32 = 0x1234_5678
        for i in 0..<burstFrames {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            let noise = Double(Int32(bitPattern: seed)) / 2_147_483_648.0
            let env = sin(.pi * Double(i) / Double(burstFrames))
            let tones = 0.4 * sin(2.0 * .pi * 280.0 * Double(i) / sampleRate)
                + 0.3 * sin(2.0 * .pi * 4_500.0 * Double(i) / sampleRate)
            out[i] = Float32(env * (0.45 * noise + tones))
        }
        return out
    }

    private func dftMagnitude(_ samples: [Float32], frequency: Double) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        let n = Double(samples.count)
        var re = 0.0
        var im = 0.0
        let omega = 2.0 * .pi * frequency / sampleRate
        for (idx, s) in samples.enumerated() {
            // Hann window minimizes spectral leakage for non-integer-cycle frequencies.
            let w = 0.5 * (1.0 - cos(2.0 * .pi * Double(idx) / n))
            let x = Double(s) * w
            let phase = omega * Double(idx)
            re += x * cos(phase)
            im -= x * sin(phase)
        }
        return (4.0 / n) * sqrt(re * re + im * im)
    }

    private func rms(_ samples: [Float32]) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        var sumSq = 0.0
        for s in samples {
            let d = Double(s)
            sumSq += d * d
        }
        return sqrt(sumSq / Double(samples.count))
    }

    private func highToLowHarmonicRatio(_ samples: [Float32], f0: Double) -> Double {
        let low = dftMagnitude(samples, frequency: f0) + dftMagnitude(samples, frequency: f0 * 2.0)
        var high = 0.0
        for h in 7...14 {
            high += dftMagnitude(samples, frequency: f0 * Double(h))
        }
        return high / max(low, 1e-9)
    }

    private func tailHighFrequencyRatio(_ samples: [Float32]) -> Double {
        // First-difference energy normalized by signal energy measures high-frequency brightness cleanly.
        guard samples.count > 2 else { return 0.0 }
        var totalSq = 0.0
        var diffSq = 0.0
        for i in 1..<samples.count {
            let cur = Double(samples[i])
            let prev = Double(samples[i - 1])
            totalSq += cur * cur
            let d = cur - prev
            diffSq += d * d
        }
        return diffSq / max(totalSq, 1e-12)
    }

    private func estimateFundamentalAutocorrelation(_ samples: [Float32], minHz: Double, maxHz: Double) -> Double {
        let minLag = max(2, Int((sampleRate / maxHz).rounded(.down)))
        let maxLag = min(samples.count / 2, Int((sampleRate / minHz).rounded(.up)))
        guard minLag < maxLag else { return 0.0 }

        var bestLag = minLag
        var bestCorr = -1.0
        let windowLen = min(4_096, samples.count - maxLag - 1)

        for lag in minLag...maxLag {
            var num = 0.0
            var e0 = 0.0
            var e1 = 0.0
            for i in 0..<windowLen {
                let a = Double(samples[i])
                let b = Double(samples[i + lag])
                num += a * b
                e0 += a * a
                e1 += b * b
            }
            let corr = num / max(sqrt(e0 * e1), 1e-12)
            if corr > bestCorr {
                bestCorr = corr
                bestLag = lag
            }
        }
        return sampleRate / Double(bestLag)
    }
}
