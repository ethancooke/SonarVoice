import Accelerate
import XCTest
@testable import SonarVoice

final class VoicePitchAndDynamicsTests: XCTestCase {

    private let sampleRate: Double = 48_000.0

    // MARK: - Helpers

    private func makeSine(frequency: Double, amplitude: Float, count: Int) -> [Float] {
        let omega = 2.0 * Double.pi * frequency / sampleRate
        return (0..<count).map { n in
            amplitude * Float(sin(omega * Double(n)))
        }
    }

    private func makeHarmonicVoice(fundamental: Double, harmonics: Int, amplitude: Float, count: Int) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for h in 1...harmonics {
            let freq = fundamental * Double(h)
            guard freq < sampleRate * 0.45 else { break }
            let weight = amplitude / Float(h)
            let omega = 2.0 * Double.pi * freq / sampleRate
            for n in 0..<count {
                out[n] += weight * Float(sin(omega * Double(n) + Double(h) * 0.37))
            }
        }
        return out
    }

    private func makeDeterministicNoise(amplitudeDB: Double, count: Int) -> [Float] {
        let peak = GainMath.linearGain(fromDB: amplitudeDB)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let unit = Float(Int64(bitPattern: state) >> 40) / Float(1 << 23)
            return unit * peak
        }
    }

    private func processInChunks(
        _ samples: inout [Float],
        chunkSize: Int = 512,
        block: (UnsafeMutablePointer<Float32>, Int) -> Void
    ) {
        let total = samples.count
        samples.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            var offset = 0
            while offset < total {
                let n = min(chunkSize, total - offset)
                block(base.advanced(by: offset), n)
                offset += n
            }
        }
    }

    private func rmsDB(_ slice: ArraySlice<Float>) -> Double {
        guard !slice.isEmpty else { return -120.0 }
        var sumSq = 0.0
        for s in slice {
            let d = Double(s)
            sumSq += d * d
        }
        let rms = sqrt(sumSq / Double(slice.count))
        return 20.0 * log10(max(rms, 1e-12))
    }

    /// Hann-windowed narrowband DFT magnitude in dBFS at an exact target frequency.
    private func narrowbandLevelDB(_ slice: ArraySlice<Float>, frequency: Double) -> Double {
        let n = slice.count
        guard n > 1 else { return -120.0 }
        let omega = 2.0 * Double.pi * frequency / sampleRate
        var re = 0.0
        var im = 0.0
        var windowSum = 0.0
        for (idx, sample) in slice.enumerated() {
            let w = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(idx) / Double(n))
            windowSum += w
            let x = Double(sample) * w
            let phase = omega * Double(idx)
            re += x * cos(phase)
            im -= x * sin(phase)
        }
        let mag = (2.0 * sqrt(re * re + im * im)) / max(windowSum, 1e-12)
        return 20.0 * log10(max(mag, 1e-12))
    }

    // MARK: - 1. Disabled Bit-Exact Pass-Through

    func testDisabledPitchShifterIsBitExactPassThrough() {
        let original = makeHarmonicVoice(fundamental: 185.0, harmonics: 10, amplitude: 0.45, count: 2_048)
        var buffer = original

        var settings = VoiceFXSettings.neutral
        settings.pitchEnabled = false
        settings.pitchSemitones = -7.0
        settings.formantShiftSemitones = -6.0
        settings.subOctaveMix = 0.8

        let shifter = VoicePitchFormantShifter()
        shifter.applyParameters(.make(from: settings, sampleRate: sampleRate))
        processInChunks(&buffer) { ptr, count in
            shifter.processMono(ptr, frameCount: count)
        }

        XCTAssertEqual(buffer.count, original.count)
        for i in 0..<original.count {
            XCTAssertEqual(buffer[i].bitPattern, original[i].bitPattern, "Sample \(i) mutated while disabled")
        }
        XCTAssertEqual(shifter.latestDetectedPitchHz(), 0.0)
    }

    func testDisabledDynamicsProcessorIsBitExactPassThrough() {
        let original = makeHarmonicVoice(fundamental: 210.0, harmonics: 12, amplitude: 0.5, count: 2_048)
        var buffer = original

        var settings = VoiceFXSettings.neutral
        settings.gateEnabled = false
        settings.compressorEnabled = false
        settings.deEsserEnabled = false

        let dynamics = VoiceDynamicsProcessor()
        dynamics.applyParameters(.make(from: settings, sampleRate: sampleRate))
        processInChunks(&buffer) { ptr, count in
            dynamics.processPreGate(ptr, frameCount: count)
            dynamics.processPostDynamics(ptr, frameCount: count)
        }

        for i in 0..<original.count {
            XCTAssertEqual(buffer[i].bitPattern, original[i].bitPattern, "Sample \(i) mutated while disabled")
        }
        let reductions = dynamics.latestReductionsDB()
        XCTAssertEqual(reductions.gate, 0.0)
        XCTAssertEqual(reductions.compressor, 0.0)
        XCTAssertEqual(reductions.deEsser, 0.0)
    }

    // MARK: - 2. Pitch Shifting (-12 st, +12 st), Sub-Octave Layering & Pitch Detection

    func testPitchShifterShifts220HzDownOneOctaveAndDetectsFundamental() throws {
        let totalFrames = 12_288
        var buffer = makeSine(frequency: 220.0, amplitude: 0.5, count: totalFrames)

        var settings = VoiceFXSettings.neutral
        settings.pitchEnabled = true
        settings.pitchSemitones = -12.0
        settings.formantShiftSemitones = -3.0 // Cancels -0.25 * (-12) so formant warp is flat for pure pitch check

        let shifter = VoicePitchFormantShifter()
        shifter.applyParameters(.make(from: settings, sampleRate: sampleRate))
        processInChunks(&buffer) { ptr, count in
            shifter.processMono(ptr, frameCount: count)
        }

        // Pitch detector should report ~220 Hz input fundamental.
        let detected = shifter.latestDetectedPitchHz()
        XCTAssertEqual(Double(detected), 220.0, accuracy: 8.0)

        let tail = Array(buffer.suffix(4_096))
        let spectrum = try XCTUnwrap(SpectrumProcessor(fftSize: 4_096, sampleRate: sampleRate, binCount: 128))
        let bins = spectrum.process(tail)
        let peakIndex = try XCTUnwrap(bins.indices.max(by: { bins[$0] < bins[$1] }))
        let peakHz = Double(spectrum.binCenterFrequencies[peakIndex])

        XCTAssertEqual(peakHz, 110.0, accuracy: 16.0, "Expected dominant FFT bin near 110 Hz, got \(peakHz) Hz")

        let level110 = narrowbandLevelDB(buffer.suffix(4_096), frequency: 110.0)
        let level220 = narrowbandLevelDB(buffer.suffix(4_096), frequency: 220.0)
        XCTAssertGreaterThan(level110 - level220, 18.0, "110 Hz shifted fundamental must dominate 220 Hz")
    }

    func testPitchShifterShifts220HzUpOneOctave() throws {
        let totalFrames = 12_288
        var buffer = makeSine(frequency: 220.0, amplitude: 0.5, count: totalFrames)

        var settings = VoiceFXSettings.neutral
        settings.pitchEnabled = true
        settings.pitchSemitones = 12.0
        settings.formantShiftSemitones = 3.0

        let shifter = VoicePitchFormantShifter()
        shifter.applyParameters(.make(from: settings, sampleRate: sampleRate))
        processInChunks(&buffer) { ptr, count in
            shifter.processMono(ptr, frameCount: count)
        }

        let tail = Array(buffer.suffix(4_096))
        let spectrum = try XCTUnwrap(SpectrumProcessor(fftSize: 4_096, sampleRate: sampleRate, binCount: 128))
        let bins = spectrum.process(tail)
        let peakIndex = try XCTUnwrap(bins.indices.max(by: { bins[$0] < bins[$1] }))
        let peakHz = Double(spectrum.binCenterFrequencies[peakIndex])

        XCTAssertEqual(peakHz, 440.0, accuracy: 30.0, "Expected dominant FFT bin near 440 Hz, got \(peakHz) Hz")

        let level440 = narrowbandLevelDB(buffer.suffix(4_096), frequency: 440.0)
        let level220 = narrowbandLevelDB(buffer.suffix(4_096), frequency: 220.0)
        XCTAssertGreaterThan(level440 - level220, 18.0, "440 Hz shifted fundamental must dominate 220 Hz")
    }

    func testSubOctaveLayeringAdds110HzEnergyUnderneath220Hz() {
        let totalFrames = 12_288
        var dryBuffer = makeSine(frequency: 220.0, amplitude: 0.5, count: totalFrames)
        var layeredBuffer = dryBuffer

        var drySettings = VoiceFXSettings.neutral
        drySettings.pitchEnabled = true
        drySettings.pitchSemitones = 0.0
        drySettings.subOctaveMix = 0.0

        var subSettings = drySettings
        subSettings.subOctaveMix = 0.65

        let dryShifter = VoicePitchFormantShifter()
        dryShifter.applyParameters(.make(from: drySettings, sampleRate: sampleRate))
        processInChunks(&dryBuffer) { ptr, count in
            dryShifter.processMono(ptr, frameCount: count)
        }

        let subShifter = VoicePitchFormantShifter()
        subShifter.applyParameters(.make(from: subSettings, sampleRate: sampleRate))
        processInChunks(&layeredBuffer) { ptr, count in
            subShifter.processMono(ptr, frameCount: count)
        }

        let drySub110 = narrowbandLevelDB(dryBuffer.suffix(4_096), frequency: 110.0)
        let layeredSub110 = narrowbandLevelDB(layeredBuffer.suffix(4_096), frequency: 110.0)
        let layeredMain220 = narrowbandLevelDB(layeredBuffer.suffix(4_096), frequency: 220.0)

        XCTAssertGreaterThan(layeredSub110 - drySub110, 25.0, "Sub-octave layer must inject strong 110 Hz energy")
        XCTAssertGreaterThan(layeredSub110, -20.0, "110 Hz sub-octave should be clearly audible")
        XCTAssertGreaterThan(layeredMain220, -14.0, "220 Hz main fundamental should remain present")
    }

    // MARK: - 3. Formant Shift Spectral Balance & NaN/Inf Safety

    func testFormantShiftAltersLowToHighHarmonicBalanceWithoutNaNOrInf() throws {
        let totalFrames = 8_192
        let source = makeHarmonicVoice(fundamental: 125.0, harmonics: 32, amplitude: 0.35, count: totalFrames)
        var giantVoice = source
        var spriteVoice = source

        var giantSettings = VoiceFXSettings.neutral
        giantSettings.pitchEnabled = true
        giantSettings.formantShiftSemitones = -9.0

        var spriteSettings = VoiceFXSettings.neutral
        spriteSettings.pitchEnabled = true
        spriteSettings.formantShiftSemitones = 9.0

        let giantShifter = VoicePitchFormantShifter()
        giantShifter.applyParameters(.make(from: giantSettings, sampleRate: sampleRate))
        processInChunks(&giantVoice) { ptr, count in
            giantShifter.processMono(ptr, frameCount: count)
        }

        let spriteShifter = VoicePitchFormantShifter()
        spriteShifter.applyParameters(.make(from: spriteSettings, sampleRate: sampleRate))
        processInChunks(&spriteVoice) { ptr, count in
            spriteShifter.processMono(ptr, frameCount: count)
        }

        XCTAssertTrue(giantVoice.allSatisfy(\.isFinite), "Negative formant warp produced non-finite samples")
        XCTAssertTrue(spriteVoice.allSatisfy(\.isFinite), "Positive formant warp produced non-finite samples")

        let spectrum = try XCTUnwrap(SpectrumProcessor(fftSize: 4_096, sampleRate: sampleRate, binCount: 64))
        let giantBins = spectrum.process(Array(giantVoice.suffix(4_096)))
        let spriteBins = spectrum.process(Array(spriteVoice.suffix(4_096)))

        let lowIndices = spectrum.binCenterFrequencies.indices.filter {
            let f = spectrum.binCenterFrequencies[$0]
            return f >= 200 && f <= 700
        }
        let highIndices = spectrum.binCenterFrequencies.indices.filter {
            let f = spectrum.binCenterFrequencies[$0]
            return f >= 2_200 && f <= 6_000
        }

        let giantLowAvg = lowIndices.map { Double(giantBins[$0]) }.reduce(0, +) / Double(lowIndices.count)
        let giantHighAvg = highIndices.map { Double(giantBins[$0]) }.reduce(0, +) / Double(highIndices.count)
        let spriteLowAvg = lowIndices.map { Double(spriteBins[$0]) }.reduce(0, +) / Double(lowIndices.count)
        let spriteHighAvg = highIndices.map { Double(spriteBins[$0]) }.reduce(0, +) / Double(highIndices.count)

        let giantLowMinusHigh = giantLowAvg - giantHighAvg
        let spriteLowMinusHigh = spriteLowAvg - spriteHighAvg
        XCTAssertGreaterThan(
            giantLowMinusHigh - spriteLowMinusHigh,
            8.0,
            "Negative formant shift must weight low harmonics relative to high harmonics far more than positive shift"
        )
    }

    // MARK: - 4. Pre-FX Noise Gate / Downward Expander

    func testNoiseGateAttenuatesQuietNoiseAndPassesSpeechLevelToneCleanly() {
        var settings = VoiceFXSettings.neutral
        settings.gateEnabled = true
        settings.gateThresholdDB = -45.0
        settings.gateRatio = 4.0
        settings.gateAttackMs = 2.0
        settings.gateReleaseMs = 60.0

        let dynamics = VoiceDynamicsProcessor()
        dynamics.applyParameters(.make(from: settings, sampleRate: sampleRate))

        // 1. Quiet -62 dBFS floor noise should be strongly attenuated.
        let noiseInput = makeDeterministicNoise(amplitudeDB: -62.0, count: 9_600)
        var gatedNoise = noiseInput
        processInChunks(&gatedNoise) { ptr, count in
            dynamics.processPreGate(ptr, frameCount: count)
        }

        let inputNoiseRMS = rmsDB(noiseInput.suffix(4_096))
        let gatedNoiseRMS = rmsDB(gatedNoise.suffix(4_096))
        let gateTelemetryOnNoise = dynamics.latestReductionsDB().gate

        XCTAssertGreaterThan(inputNoiseRMS - gatedNoiseRMS, 20.0, "Expected >= 20 dB noise floor attenuation")
        XCTAssertGreaterThan(gateTelemetryOnNoise, 15.0, "Expected positive gate reduction dB telemetry on noise")

        // 2. -12 dBFS vocal tone should open the gate cleanly to ~0 dB attenuation.
        let speechInput = makeSine(frequency: 220.0, amplitude: GainMath.linearGain(fromDB: -12.0), count: 9_600)
        var gatedSpeech = speechInput
        processInChunks(&gatedSpeech) { ptr, count in
            dynamics.processPreGate(ptr, frameCount: count)
        }

        let inputSpeechRMS = rmsDB(speechInput.suffix(4_096))
        let gatedSpeechRMS = rmsDB(gatedSpeech.suffix(4_096))
        XCTAssertEqual(gatedSpeechRMS, inputSpeechRMS, accuracy: 0.25, "-12 dBFS tone must pass through cleanly")
        XCTAssertLessThan(dynamics.latestReductionsDB().gate, 0.1)
    }

    // MARK: - 5. Vocal Compressor

    func testCompressorReducesDynamicRangeBetweenLoudAndQuietTones() {
        var settings = VoiceFXSettings.neutral
        settings.compressorEnabled = true
        settings.compressorThresholdDB = -20.0
        settings.compressorRatio = 4.0
        settings.compressorAttackMs = 3.0
        settings.compressorReleaseMs = 80.0
        settings.compressorMakeupDB = 0.0

        let params = VoiceDynamicsParameters.make(from: settings, sampleRate: sampleRate)

        let quietIn = makeSine(frequency: 250.0, amplitude: GainMath.linearGain(fromDB: -24.0), count: 9_600)
        var quietOut = quietIn
        let quietProc = VoiceDynamicsProcessor()
        quietProc.applyParameters(params)
        processInChunks(&quietOut) { ptr, count in
            quietProc.processPostDynamics(ptr, frameCount: count)
        }

        let loudIn = makeSine(frequency: 250.0, amplitude: GainMath.linearGain(fromDB: -6.0), count: 9_600)
        var loudOut = loudIn
        let loudProc = VoiceDynamicsProcessor()
        loudProc.applyParameters(params)
        processInChunks(&loudOut) { ptr, count in
            loudProc.processPostDynamics(ptr, frameCount: count)
        }

        let inputSpreadDB = rmsDB(loudIn.suffix(4_096)) - rmsDB(quietIn.suffix(4_096))
        let outputSpreadDB = rmsDB(loudOut.suffix(4_096)) - rmsDB(quietOut.suffix(4_096))

        XCTAssertEqual(inputSpreadDB, 18.0, accuracy: 0.2)
        XCTAssertLessThan(outputSpreadDB, 11.5, "4:1 compressor must narrow the 18 dB input spread")
        XCTAssertGreaterThan(loudProc.latestReductionsDB().compressor, 5.5, "Expected > 5.5 dB compressor reduction")
    }

    // MARK: - 6. Sidechain Dynamic De-Esser

    func testDynamicDeEsserAttenuates6400HzBurstWhileLeaving300HzVocalUntouched() {
        var settings = VoiceFXSettings.neutral
        settings.deEsserEnabled = true
        settings.deEsserFrequencyHz = 6_400.0
        settings.deEsserThresholdDB = -24.0
        settings.deEsserMaxReductionDB = 10.0

        let params = VoiceDynamicsParameters.make(from: settings, sampleRate: sampleRate)

        // Loud 6400 Hz sibilant burst (-6 dBFS) should trigger de-essing attenuation.
        let sibilantIn = makeSine(frequency: 6_400.0, amplitude: GainMath.linearGain(fromDB: -6.0), count: 9_600)
        var sibilantOut = sibilantIn
        let sibilantProc = VoiceDynamicsProcessor()
        sibilantProc.applyParameters(params)
        processInChunks(&sibilantOut) { ptr, count in
            sibilantProc.processPostDynamics(ptr, frameCount: count)
        }

        let sibilantAttenuationDB = rmsDB(sibilantIn.suffix(4_096)) - rmsDB(sibilantOut.suffix(4_096))
        XCTAssertGreaterThan(sibilantAttenuationDB, 6.0, "6400 Hz burst must be attenuated by dynamic de-esser")
        XCTAssertGreaterThan(sibilantProc.latestReductionsDB().deEsser, 6.0)

        // equally loud 300 Hz fundamental vocal tone (-6 dBFS) must remain untouched.
        let vocalIn = makeSine(frequency: 300.0, amplitude: GainMath.linearGain(fromDB: -6.0), count: 9_600)
        var vocalOut = vocalIn
        let vocalProc = VoiceDynamicsProcessor()
        vocalProc.applyParameters(params)
        processInChunks(&vocalOut) { ptr, count in
            vocalProc.processPostDynamics(ptr, frameCount: count)
        }

        let vocalDeltaDB = abs(rmsDB(vocalIn.suffix(4_096)) - rmsDB(vocalOut.suffix(4_096)))
        XCTAssertLessThan(vocalDeltaDB, 0.15, "300 Hz vocal tone must pass through dynamic de-esser untouched")
        XCTAssertLessThan(vocalProc.latestReductionsDB().deEsser, 0.1)
    }

    // MARK: - 7. Full Master VoiceFXProcessor Integration Across All 10 Built-in Presets

    func testFullVoiceFXProcessorRunsAllTenBuiltInPresetsCleanly() {
        let processor = VoiceFXProcessor()
        let input = makeHarmonicVoice(fundamental: 145.0, harmonics: 6, amplitude: 0.35, count: 9_600)

        // 1. Disabled rack must be bit-exact pass-through.
        var disabledOut = input
        processor.apply(settings: .neutral, sampleRate: sampleRate)
        processInChunks(&disabledOut) { ptr, count in
            processor.drainCommands()
            processor.processMono(ptr, frameCount: count)
        }
        XCTAssertEqual(disabledOut, input)

        // 2. Every shipped character preset (including Ancient Dragon) must render finite, non-silent audio.
        processor.setIOConsumerActive(true)
        defer { processor.setIOConsumerActive(false) }

        for preset in VoiceFXPreset.builtInPresets {
            var out = input
            processor.requestStateReset()
            processor.apply(settings: preset.settings, sampleRate: sampleRate)
            processInChunks(&out) { ptr, count in
                processor.drainCommands()
                processor.processMono(ptr, frameCount: count)
            }
            XCTAssertTrue(out.allSatisfy { $0.isFinite }, "Non-finite output in preset \(preset.name)")
            let tailRMS = rmsDB(out.suffix(4_096))
            XCTAssertGreaterThan(tailRMS, -40.0, "Preset \(preset.name) produced unexpectedly quiet output (\(tailRMS) dB)")
            XCTAssertNotEqual(out, input, "Enabled preset \(preset.name) did not alter input")
        }

        let dragon = VoiceFXPreset.builtInPresets.first { $0.id == VoiceFXPresetID.ancientDragon }!
        var dragonOut = input
        processor.requestStateReset()
        processor.apply(settings: dragon.settings, sampleRate: sampleRate)
        processInChunks(&dragonOut) { ptr, count in
            processor.drainCommands()
            processor.processMono(ptr, frameCount: count)
        }
        let meters = processor.latestMeterSnapshot()
        XCTAssertGreaterThan(meters.detectedPitchHz, 120.0, "Expected live pitch tracker active on Ancient Dragon")
    }
}
