import Accelerate
import Foundation
import XCTest
@testable import SonarVoice

/// Exhaustive acoustic & numerical verification of every Voice FX dial
/// (at low, default, and high positions), every macro slider, every reverb room
/// style, and every built-in character preset using a realistic synthetic speech
/// signal (voiced vowel harmonics + vocal formants + 6.5 kHz sibilant burst +
/// quiet room-noise pause).
final class VoiceFXDialVerificationTests: XCTestCase {

    private let sampleRate: Double = 48_000.0

    // MARK: - Synthetic Speech & Acoustic Measurement Helpers

    /// Generates a 1.5-second realistic vocal test phrase at 48 kHz:
    /// - 0.00–0.25 s: quiet room noise (-60 dBFS) for noise gate testing
    /// - 0.25–0.95 s: voiced speech (125 Hz saw/pulse harmonics shaped by vocal formants) at ~-16 dBFS RMS
    /// - 0.95–1.15 s: sibilant `/s/` burst centered around 6.4 kHz for de-esser testing
    /// - 1.15–1.50 s: trailing silence for reverb/delay tail measurement
    private func makeSyntheticVoicePhrase(seconds: Double = 1.5) -> [Float] {
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var rng: UInt32 = 0x1357_9BDF
        func nextNoise() -> Float {
            rng ^= rng << 13
            rng ^= rng >> 17
            rng ^= rng << 5
            return Float(Int32(bitPattern: rng)) * (1.0 / 2_147_483_648.0)
        }

        // Vocal formant shaping filters (F1=550 Hz, F2=1550 Hz, F3=2600 Hz) + sibilant bandpass (6400 Hz)
        let f1 = BiquadCoefficients.peaking(frequency: 550, gainDB: 7.5, q: 3.0, sampleRate: sampleRate)
        let f2 = BiquadCoefficients.peaking(frequency: 1_550, gainDB: 5.5, q: 3.5, sampleRate: sampleRate)
        let lp = BiquadCoefficients.lowPass(frequency: 3_800, q: 0.707, sampleRate: sampleRate)
        let sibHP = BiquadCoefficients.highPass(frequency: 5_200, q: 0.8, sampleRate: sampleRate)
        let sibLP = BiquadCoefficients.lowPass(frequency: 7_800, q: 0.8, sampleRate: sampleRate)

        var z1a = 0.0, z2a = 0.0, z1b = 0.0, z2b = 0.0, z1c = 0.0, z2c = 0.0
        var s1a = 0.0, s2a = 0.0, s1b = 0.0, s2b = 0.0
        func biquad(_ x: Double, _ c: BiquadCoefficients, _ z1: inout Double, _ z2: inout Double) -> Double {
            let y = c.b0 * x + z1
            z1 = c.b1 * x + z2 - c.a1 * y
            z2 = c.b2 * x - c.a2 * y
            return y
        }

        let quietEnd = Int(0.25 * sampleRate)
        let voicedEnd = Int(0.95 * sampleRate)
        let sibEnd = Int(1.15 * sampleRate)

        for i in 0..<count {
            let t = Double(i) / sampleRate
            if i < quietEnd {
                // Quiet room floor (~-60 dBFS)
                out[i] = nextNoise() * 0.0018
            } else if i < voicedEnd {
                // Rich 125 Hz voiced harmonic stack (harmonics 1..18 with natural -6 dB/oct rolloff)
                var raw = 0.0
                for h in 1...18 {
                    let freq = 125.0 * Double(h)
                    let amp = 1.0 / Double(h)
                    raw += amp * sin(2.0 * .pi * freq * t)
                }
                var shaped = biquad(raw, f1, &z1a, &z2a)
                shaped = biquad(shaped, f2, &z1b, &z2b)
                shaped = biquad(shaped, lp, &z1c, &z2c)
                // Smooth 15 ms fade in/out envelope
                let envIn = min(1.0, Double(i - quietEnd) / (0.015 * sampleRate))
                let envOut = min(1.0, Double(voicedEnd - i) / (0.015 * sampleRate))
                out[i] = Float(shaped * 0.14 * envIn * envOut)
            } else if i < sibEnd {
                // Unvoiced sibilance (/s/) around 6.4 kHz (~-14 dBFS)
                let n = Double(nextNoise())
                var sib = biquad(n, sibHP, &s1a, &s2a)
                sib = biquad(sib, sibLP, &s1b, &s2b)
                let envIn = min(1.0, Double(i - voicedEnd) / (0.010 * sampleRate))
                let envOut = min(1.0, Double(sibEnd - i) / (0.010 * sampleRate))
                out[i] = Float(sib * 0.45 * envIn * envOut)
            } else {
                out[i] = 0.0
            }
        }
        return out
    }

    private func runVoiceFX(_ settings: VoiceFXSettings, input: [Float], blockSize: Int = 512) -> ([Float], VoiceFXMeterSnapshot) {
        let fx = VoiceFXProcessor(maxSampleRate: sampleRate)
        fx.apply(settings: settings, sampleRate: sampleRate)
        var buf = input
        var offset = 0
        while offset < buf.count {
            let n = min(blockSize, buf.count - offset)
            buf.withUnsafeMutableBufferPointer { ptr in
                fx.processMono(ptr.baseAddress!.advanced(by: offset), frameCount: n)
            }
            offset += n
        }
        return (buf, fx.latestMeterSnapshot())
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for s in samples { sum += Double(s) * Double(s) }
        return sqrt(sum / Double(samples.count))
    }

    private func rmsDB(_ samples: ArraySlice<Float>) -> Double {
        20.0 * log10(max(rms(samples), 1e-9))
    }

    private func peak(_ samples: [Float]) -> Float {
        var p: Float = 0
        for s in samples {
            XCTAssertTrue(s.isFinite, "Found non-finite sample (NaN/Inf)")
            p = max(p, abs(s))
        }
        return p
    }

    private func bandEnergy(_ samples: ArraySlice<Float>, lowHz: Double, highHz: Double) -> Double {
        let hp = BiquadCoefficients.highPass(frequency: lowHz, q: 0.707, sampleRate: sampleRate)
        let lp = BiquadCoefficients.lowPass(frequency: highHz, q: 0.707, sampleRate: sampleRate)
        var z1a = 0.0, z2a = 0.0, z1b = 0.0, z2b = 0.0
        var sum = 0.0
        for s in samples {
            let x = Double(s)
            let y1 = hp.b0 * x + z1a
            z1a = hp.b1 * x + z2a - hp.a1 * y1
            z2a = hp.b2 * x - hp.a2 * y1
            let y2 = lp.b0 * y1 + z1b
            z1b = lp.b1 * y1 + z2b - lp.a1 * y2
            z2b = lp.b2 * y1 - lp.a2 * y2
            sum += y2 * y2
        }
        return sqrt(sum / Double(max(samples.count, 1)))
    }

    private func goertzelMagnitude(_ samples: ArraySlice<Float>, freqHz: Double) -> Double {
        let w = 2.0 * .pi * freqHz / sampleRate
        let coeff = 2.0 * cos(w)
        var q1 = 0.0, q2 = 0.0
        for s in samples {
            let q0 = coeff * q1 - q2 + Double(s)
            q2 = q1
            q1 = q0
        }
        return sqrt(max(0.0, q1 * q1 + q2 * q2 - coeff * q1 * q2)) / Double(max(samples.count, 1))
    }

    private func differenceRMS(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var sum = 0.0
        var ia = a.startIndex
        var ib = b.startIndex
        for _ in 0..<n {
            let d = Double(a[ia] - b[ib])
            sum += d * d
            ia += 1
            ib += 1
        }
        return sqrt(sum / Double(n))
    }

    // MARK: - 1. Pitch, Formant, Sub-Octave & Harmony Dials (#1, #2)

    func testPitchAndLayeringDialsLowDefaultHigh() {
        let phrase = makeSyntheticVoicePhrase()
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)

        // Pitch semitones: -12 st (octave down) vs 0 st vs +12 st (octave up)
        var sDown = VoiceFXSettings(isEnabled: true, pitchEnabled: true, pitchSemitones: -12.0)
        var sZero = VoiceFXSettings(isEnabled: true, pitchEnabled: true, pitchSemitones: 0.0)
        var sUp = VoiceFXSettings(isEnabled: true, pitchEnabled: true, pitchSemitones: 12.0)

        let (outDown, _) = runVoiceFX(sDown, input: phrase)
        let (outZero, _) = runVoiceFX(sZero, input: phrase)
        let (outUp, _) = runVoiceFX(sUp, input: phrase)

        XCTAssertLessThan(peak(outDown), 1.5)
        XCTAssertLessThan(peak(outUp), 1.5)
        // Shifting -12 st moves 125 Hz fundamental down to ~62.5 Hz; +12 st moves it up to ~250 Hz.
        let subEnergyDown = goertzelMagnitude(outDown[voicedSlice], freqHz: 62.5)
        let subEnergyZero = goertzelMagnitude(outZero[voicedSlice], freqHz: 62.5)
        XCTAssertGreaterThan(subEnergyDown, subEnergyZero * 2.5, "Pitch -12 st must shift 125 Hz down to ~62.5 Hz")
        let f125Up = goertzelMagnitude(outUp[voicedSlice], freqHz: 125.0)
        let f125Zero = goertzelMagnitude(outZero[voicedSlice], freqHz: 125.0)
        XCTAssertLessThan(f125Up, f125Zero * 0.4, "Pitch +12 st must vacate 125 Hz fundamental")

        // Formant shift: -12 st (darker/deeper throat) vs 0 st vs +12 st (brighter/smaller throat)
        sDown = VoiceFXSettings(isEnabled: true, pitchEnabled: true, formantShiftSemitones: -12.0)
        sZero = VoiceFXSettings(isEnabled: true, pitchEnabled: true, formantShiftSemitones: 0.0)
        sUp = VoiceFXSettings(isEnabled: true, pitchEnabled: true, formantShiftSemitones: 12.0)
        let (fDark, _) = runVoiceFX(sDown, input: phrase)
        let (fNeutral, _) = runVoiceFX(sZero, input: phrase)
        let (fBright, _) = runVoiceFX(sUp, input: phrase)

        let ratioDark = bandEnergy(fDark[voicedSlice], lowHz: 1_500, highHz: 4_500)
            / max(bandEnergy(fDark[voicedSlice], lowHz: 150, highHz: 600), 1e-6)
        let ratioNeutral = bandEnergy(fNeutral[voicedSlice], lowHz: 1_500, highHz: 4_500)
            / max(bandEnergy(fNeutral[voicedSlice], lowHz: 150, highHz: 600), 1e-6)
        let ratioBright = bandEnergy(fBright[voicedSlice], lowHz: 1_500, highHz: 4_500)
            / max(bandEnergy(fBright[voicedSlice], lowHz: 150, highHz: 600), 1e-6)
        XCTAssertLessThan(ratioDark, ratioNeutral, "Formant -12 st must darken vocal spectrum")
        XCTAssertGreaterThan(ratioBright, ratioNeutral, "Formant +12 st must brighten vocal spectrum")

        // Sub-octave mix: 0% vs 50% vs 100% increases 62.5 Hz sub energy monotonically
        let subLevels = [0.0, 0.5, 1.0].map { mix -> Double in
            let s = VoiceFXSettings(isEnabled: true, pitchEnabled: true, subOctaveMix: mix)
            let (out, _) = runVoiceFX(s, input: phrase)
            XCTAssertLessThan(peak(out), 1.5)
            return goertzelMagnitude(out[voicedSlice], freqHz: 62.5)
        }
        XCTAssertLessThan(subLevels[0], subLevels[1])
        XCTAssertLessThan(subLevels[1], subLevels[2])

        // Harmony shift (-7 st vs +7 st) & Harmony mix (0% vs 100%)
        let (hOff, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, pitchEnabled: true, harmonySemitones: 7.0, harmonyMix: 0.0), input: phrase)
        let (hUp, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, pitchEnabled: true, harmonySemitones: 7.0, harmonyMix: 1.0), input: phrase)
        let (hDown, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, pitchEnabled: true, harmonySemitones: -7.0, harmonyMix: 1.0), input: phrase)
        XCTAssertGreaterThan(differenceRMS(hOff[voicedSlice], hUp[voicedSlice]), 0.02)
        XCTAssertGreaterThan(differenceRMS(hUp[voicedSlice], hDown[voicedSlice]), 0.02)

        // Dry voice blend: 0% vs 100% with -7 st pitch restores original 125 Hz fundamental
        let (dryZero, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, pitchEnabled: true, pitchSemitones: -7.0, pitchDryMix: 0.0), input: phrase)
        let (dryFull, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, pitchEnabled: true, pitchSemitones: -7.0, pitchDryMix: 1.0), input: phrase)
        XCTAssertGreaterThan(
            goertzelMagnitude(dryFull[voicedSlice], freqHz: 125.0),
            goertzelMagnitude(dryZero[voicedSlice], freqHz: 125.0) * 1.8,
            "Dry voice blend must restore original fundamental alongside shifted voice"
        )
    }

    // MARK: - 2. Texture & Character FX Dials (#3–#7)

    func testTextureDialsLowDefaultHigh() {
        let phrase = makeSyntheticVoicePhrase()
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)

        // #3 Drive Amount (0%, 50%, 100%) & Tone (-1.0 dark vs 0.0 vs +1.0 bright)
        let driveOuts = [0.0, 0.5, 1.0].map { amt -> [Float] in
            let (out, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, driveEnabled: true, driveAmount: amt, driveTone: 0.0), input: phrase)
            XCTAssertLessThan(peak(out), 1.4, "Drive output must stay bounded")
            return out
        }
        // Higher drive increases harmonic distortion (THD) monotonically on a 200 Hz vocal fundamental
        // while auto-leveling keeps speech loudness delta smooth (< 5.5 dB).
        let tone200 = (0..<Int(0.4 * sampleRate)).map { Float(0.25 * sin(2.0 * .pi * 200.0 * Double($0) / sampleRate)) }
        let toneSlice = Int(0.05 * sampleRate)..<Int(0.35 * sampleRate)
        let thdRatios = [0.0, 0.5, 1.0].map { amt -> Double in
            let (out, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, driveEnabled: true, driveAmount: amt, driveTone: 0.0), input: tone200)
            let fund = goertzelMagnitude(out[toneSlice], freqHz: 200.0)
            let h2 = goertzelMagnitude(out[toneSlice], freqHz: 400.0)
            let h3 = goertzelMagnitude(out[toneSlice], freqHz: 600.0)
            let h5 = goertzelMagnitude(out[toneSlice], freqHz: 1_000.0)
            return sqrt(h2 * h2 + h3 * h3 + h5 * h5) / max(fund, 1e-6)
        }
        XCTAssertLessThan(thdRatios[0], thdRatios[1], "Drive 50% must generate more harmonics than 0%")
        XCTAssertLessThan(thdRatios[1], thdRatios[2], "Drive 100% must generate more harmonics than 50%")
        let driveRMSJumpDB = rmsDB(driveOuts[2][voicedSlice]) - rmsDB(driveOuts[0][voicedSlice])
        NSLog("DialAudit Drive 0->100%% RMS delta: %.2f dB, THD=%.3f/%.3f/%.3f", driveRMSJumpDB, thdRatios[0], thdRatios[1], thdRatios[2])
        XCTAssertLessThan(driveRMSJumpDB, 5.5, "Drive auto-leveling must prevent extreme loudness spikes at 100%")
        XCTAssertGreaterThan(driveRMSJumpDB, -3.0, "Drive must not collapse level at 100%")

        let (toneDark, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, driveEnabled: true, driveAmount: 0.4, driveTone: -1.0),
            input: phrase
        )
        let (toneBright, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, driveEnabled: true, driveAmount: 0.4, driveTone: 1.0),
            input: phrase
        )
        let darkHF = bandEnergy(toneDark[voicedSlice], lowHz: 2_000, highHz: 8_000)
            / max(bandEnergy(toneDark[voicedSlice], lowHz: 100, highHz: 400), 1e-6)
        let brightHF = bandEnergy(toneBright[voicedSlice], lowHz: 2_000, highHz: 8_000)
            / max(bandEnergy(toneBright[voicedSlice], lowHz: 100, highHz: 400), 1e-6)
        XCTAssertGreaterThan(brightHF, darkHF * 2.5, "Drive tone -1 to +1 must dramatically tilt spectral balance")

        // #5 8-Band Vocoder Pitch (55 Hz vs 180 Hz vs 330 Hz) & Mix (0% vs 50% vs 100%)
        let (vocOff, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, robotizeEnabled: true, robotFrequencyHz: 120, robotMix: 0.0),
            input: phrase
        )
        let (vocMid, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, robotizeEnabled: true, robotFrequencyHz: 120, robotMix: 0.5),
            input: phrase
        )
        let (vocFull, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, robotizeEnabled: true, robotFrequencyHz: 120, robotMix: 1.0),
            input: phrase
        )
        let (vocHigh, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, robotizeEnabled: true, robotFrequencyHz: 260, robotMix: 1.0),
            input: phrase
        )
        XCTAssertEqual(differenceRMS(vocOff[voicedSlice], phrase[voicedSlice]), 0.0, accuracy: 1e-5, "Vocoder mix 0% must be dry")
        XCTAssertLessThan(differenceRMS(vocMid[voicedSlice], phrase[voicedSlice]), differenceRMS(vocFull[voicedSlice], phrase[voicedSlice]))
        XCTAssertGreaterThan(differenceRMS(vocFull[voicedSlice], vocHigh[voicedSlice]), 0.02, "Vocoder pitch dial must audibly shift carrier pitch")
        XCTAssertLessThan(peak(vocFull), 1.3)
    }

    func testRingModCrusherAndChorusDialsLowDefaultHigh() {
        let phrase = makeSyntheticVoicePhrase()
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)

        // #4 Ring Modulator Carrier (20 Hz vs 800 Hz) & Mix (0% vs 50% vs 100%)
        let (rm0, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, ringModEnabled: true, ringModFrequencyHz: 90, ringModMix: 0.0),
            input: phrase
        )
        let (rm50, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, ringModEnabled: true, ringModFrequencyHz: 90, ringModMix: 0.5),
            input: phrase
        )
        let (rm100, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, ringModEnabled: true, ringModFrequencyHz: 90, ringModMix: 1.0),
            input: phrase
        )
        let (rmHigh, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, ringModEnabled: true, ringModFrequencyHz: 600, ringModMix: 1.0),
            input: phrase
        )
        XCTAssertEqual(differenceRMS(rm0[voicedSlice], phrase[voicedSlice]), 0.0, accuracy: 1e-5)
        XCTAssertLessThan(differenceRMS(rm50[voicedSlice], phrase[voicedSlice]), differenceRMS(rm100[voicedSlice], phrase[voicedSlice]))
        XCTAssertGreaterThan(differenceRMS(rm100[voicedSlice], rmHigh[voicedSlice]), 0.02)

        // #6 Bitcrusher Bit Depth (16 -> 4 bits), Downsample (1x -> 16x), Mix (0% -> 100%)
        let (crClean, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, crusherEnabled: true, bitDepth: 16, downsampleFactor: 1, crusherMix: 1.0),
            input: phrase
        )
        let (cr4Bit, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, crusherEnabled: true, bitDepth: 4, downsampleFactor: 1, crusherMix: 1.0),
            input: phrase
        )
        let (crDS16, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, crusherEnabled: true, bitDepth: 16, downsampleFactor: 16, crusherMix: 1.0),
            input: phrase
        )
        let (crMix0, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, crusherEnabled: true, bitDepth: 4, downsampleFactor: 16, crusherMix: 0.0),
            input: phrase
        )
        XCTAssertEqual(differenceRMS(crMix0[voicedSlice], phrase[voicedSlice]), 0.0, accuracy: 1e-5)
        XCTAssertGreaterThan(differenceRMS(cr4Bit[voicedSlice], crClean[voicedSlice]), 0.02, "4-bit quantization must audibly crunch signal")
        XCTAssertGreaterThan(differenceRMS(crDS16[voicedSlice], crClean[voicedSlice]), 0.02, "16x downsample must audibly alias signal")

        // #7 Chorus Rate (0.1 vs 5.0 Hz), Depth (1 vs 15 ms), Mix (0% vs 100%)
        let (ch0, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, chorusEnabled: true, chorusRateHz: 0.8, chorusDepthMs: 6.0, chorusMix: 0.0),
            input: phrase
        )
        let (ch1, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, chorusEnabled: true, chorusRateHz: 0.2, chorusDepthMs: 2.0, chorusMix: 0.6),
            input: phrase
        )
        let (ch2, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, chorusEnabled: true, chorusRateHz: 4.5, chorusDepthMs: 14.0, chorusMix: 0.6),
            input: phrase
        )
        XCTAssertEqual(differenceRMS(ch0[voicedSlice], phrase[voicedSlice]), 0.0, accuracy: 1e-5)
        XCTAssertGreaterThan(differenceRMS(ch1[voicedSlice], phrase[voicedSlice]), 0.01)
        XCTAssertGreaterThan(differenceRMS(ch1[voicedSlice], ch2[voicedSlice]), 0.01)
    }

    // MARK: - 3. Cleanup & Vocal Dynamics Dials (#10–#12)

    func testDynamicsDialsLowDefaultHigh() {
        let phrase = makeSyntheticVoicePhrase()
        let quietSlice = Int(0.05 * sampleRate)..<Int(0.22 * sampleRate)
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)
        let sibSlice = Int(0.98 * sampleRate)..<Int(1.12 * sampleRate)

        // #10 Noise Gate: Threshold (-70 open vs -45 normal vs -15 aggressive on softer speech)
        let softPhrase = phrase.map { $0 * 0.35 } // voiced peak ~-17.4 dBFS, below -15 dB threshold
        let (gOpen, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -70.0), input: phrase)
        let (gMid, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -45.0), input: phrase)
        let (gTightSoft, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -15.0), input: softPhrase)
        let (gOpenSoft, _) = runVoiceFX(VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -70.0), input: softPhrase)
        // At -45 dB: quiet floor (-60 dBFS) is strongly attenuated while voiced speech passes intact
        XCTAssertLessThan(rmsDB(gMid[quietSlice]), rmsDB(gOpen[quietSlice]) - 15.0, "Gate at -45 dB must suppress -60 dBFS room noise")
        XCTAssertEqual(rmsDB(gMid[voicedSlice]), rmsDB(phrase[voicedSlice]), accuracy: 1.0, "Gate at -45 dB must pass speech cleanly")
        XCTAssertLessThan(
            rmsDB(gTightSoft[voicedSlice]),
            rmsDB(gOpenSoft[voicedSlice]) - 4.0,
            "Gate at -15 dB must attenuate speech below -15 dBFS peak"
        )

        // Gate Release (20 ms fast vs 500 ms slow) after speech ends
        let releaseSlice = Int(1.16 * sampleRate)..<Int(1.26 * sampleRate)
        var tailProbe = phrase
        for i in releaseSlice { tailProbe[i] = 0.002 * sin(Float(i) * 0.1) }
        let (gFast, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -35.0, gateReleaseMs: 20.0),
            input: tailProbe
        )
        let (gSlow, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, gateEnabled: true, gateThresholdDB: -35.0, gateReleaseMs: 500.0),
            input: tailProbe
        )
        XCTAssertLessThan(rms(gFast[releaseSlice]), rms(gSlow[releaseSlice]), "Faster gate release must close more quickly after speech ends")

        // #11 Compressor: Threshold (-40 vs -18 vs 0 dB), Ratio (1.5 vs 12), Makeup (0 vs +12 dB)
        let (cOff, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, compressorEnabled: true, compressorThresholdDB: 0.0, compressorRatio: 4.0, compressorMakeupDB: 0.0),
            input: phrase
        )
        let (cLowThr, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, compressorEnabled: true, compressorThresholdDB: -36.0, compressorRatio: 6.0, compressorMakeupDB: 0.0),
            input: phrase
        )
        let (cMakeup, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, compressorEnabled: true, compressorThresholdDB: -18.0, compressorRatio: 4.0, compressorMakeupDB: 12.0),
            input: phrase
        )
        let (cNoMakeup, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, compressorEnabled: true, compressorThresholdDB: -18.0, compressorRatio: 4.0, compressorMakeupDB: 0.0),
            input: phrase
        )
        XCTAssertLessThan(rmsDB(cLowThr[voicedSlice]), rmsDB(cOff[voicedSlice]) - 4.0, "Lower compressor threshold must apply more gain reduction")
        XCTAssertEqual(
            rmsDB(cMakeup[voicedSlice]) - rmsDB(cNoMakeup[voicedSlice]),
            12.0,
            accuracy: 0.25,
            "Compressor makeup dial must match dB accurately"
        )

        // #12 Dynamic De-Esser: Frequency (6400 Hz), Threshold (-45 vs -6), Max Cut (0 vs 15 dB)
        let (de0, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, deEsserEnabled: true, deEsserFrequencyHz: 6_400, deEsserThresholdDB: -35, deEsserMaxReductionDB: 0.0),
            input: phrase
        )
        let (de6, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, deEsserEnabled: true, deEsserFrequencyHz: 6_400, deEsserThresholdDB: -35, deEsserMaxReductionDB: 6.0),
            input: phrase
        )
        let (de15, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, deEsserEnabled: true, deEsserFrequencyHz: 6_400, deEsserThresholdDB: -35, deEsserMaxReductionDB: 15.0),
            input: phrase
        )
        // Sibilant /s/ burst is reduced monotonically as Max Cut increases, while voiced vowels stay untouched
        XCTAssertLessThan(rmsDB(de6[sibSlice]), rmsDB(de0[sibSlice]) - 1.5, "De-esser must attenuate 6.4 kHz sibilance")
        XCTAssertLessThan(rmsDB(de15[sibSlice]), rmsDB(de6[sibSlice]) - 1.0, "Higher Max Cut must increase sibilance reduction")
        XCTAssertEqual(rmsDB(de15[voicedSlice]), rmsDB(de0[voicedSlice]), accuracy: 0.5, "De-esser must not dull mid/low voiced vowels")
    }

    // MARK: - 4. Space & Environment FX Dials + Room Styles (#8, #9)

    func testSpaceDialsAndAllReverbStyles() {
        let phrase = makeSyntheticVoicePhrase()
        let tailSlice = Int(1.18 * sampleRate)..<Int(1.48 * sampleRate)

        // All 4 Reverb styles with their room defaults produce audible tail energy and distinct acoustics
        var styleTails: [VoiceReverbStyle: Double] = [:]
        for style in VoiceReverbStyle.allCases {
            let s = VoiceFXSettings(
                isEnabled: true,
                reverbEnabled: true,
                reverbStyle: style,
                reverbDecay: style.defaultDecay,
                reverbDamping: style.defaultDamping,
                reverbMix: style.defaultMix
            )
            let (out, _) = runVoiceFX(s, input: phrase)
            XCTAssertLessThan(peak(out), 1.5)
            styleTails[style] = rms(out[tailSlice])
            XCTAssertGreaterThan(styleTails[style]!, 1e-4, "\(style.displayName) must produce measurable reverb tail")
        }
        XCTAssertGreaterThan(styleTails[.cavern]!, styleTails[.smallRoom]! * 3.0, "Dark Cavern tail must ring much longer than Tight Booth")
        XCTAssertGreaterThan(styleTails[.cathedral]!, styleTails[.smallRoom]! * 3.0, "Cathedral Hall tail must ring much longer than Tight Booth")

        // Reverb Decay (0.1 vs 0.95), Damping (0.0 bright vs 1.0 dark), Mix (0.0 vs 0.75)
        let (revShort, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, reverbEnabled: true, reverbStyle: .cathedral, reverbDecay: 0.1, reverbDamping: 0.3, reverbMix: 0.4),
            input: phrase
        )
        let (revLong, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, reverbEnabled: true, reverbStyle: .cathedral, reverbDecay: 0.95, reverbDamping: 0.3, reverbMix: 0.4),
            input: phrase
        )
        XCTAssertGreaterThan(rms(revLong[tailSlice]), rms(revShort[tailSlice]) * 2.0, "Reverb Decay must lengthen tail")

        let (revBright, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, reverbEnabled: true, reverbStyle: .cathedral, reverbDecay: 0.8, reverbDamping: 0.0, reverbMix: 0.5),
            input: phrase
        )
        let (revDark, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, reverbEnabled: true, reverbStyle: .cathedral, reverbDecay: 0.8, reverbDamping: 1.0, reverbMix: 0.5),
            input: phrase
        )
        XCTAssertGreaterThan(
            bandEnergy(revBright[tailSlice], lowHz: 3_000, highHz: 10_000),
            bandEnergy(revDark[tailSlice], lowHz: 3_000, highHz: 10_000) * 1.5,
            "Reverb Damping must attenuate high frequencies in tail"
        )

        let (revDry, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, reverbEnabled: true, reverbStyle: .cathedral, reverbDecay: 0.8, reverbDamping: 0.4, reverbMix: 0.0),
            input: phrase
        )
        XCTAssertLessThan(rms(revDry[tailSlice]), 1e-6, "Reverb Mix 0% must produce silent tail")

        // Delay Time (40 ms vs 250 ms), Feedback (0% vs 70%), Mix (0% vs 60%)
        let (delDry, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, delayEnabled: true, delayTimeMs: 180, delayFeedback: 0.5, delayMix: 0.0),
            input: phrase
        )
        let (delLowFB, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, delayEnabled: true, delayTimeMs: 120, delayFeedback: 0.05, delayMix: 0.4),
            input: phrase
        )
        let (delHighFB, _) = runVoiceFX(
            VoiceFXSettings(isEnabled: true, delayEnabled: true, delayTimeMs: 120, delayFeedback: 0.70, delayMix: 0.4),
            input: phrase
        )
        XCTAssertLessThan(rms(delDry[tailSlice]), 1e-6, "Delay Mix 0% must leave no echo tail")
        XCTAssertGreaterThan(rms(delHighFB[tailSlice]), rms(delLowFB[tailSlice]) * 2.0, "Higher delay feedback must sustain echo tail longer")
    }

    // MARK: - 5. All 10 Built-In Presets + Macros Loudness & Stability Audit

    func testAllBuiltInPresetsHaveHealthyLoudnessAndZeroArtifacts() {
        let phrase = makeSyntheticVoicePhrase()
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)
        let dryRMSDB = rmsDB(phrase[voicedSlice])
        NSLog("DialAudit Dry Voice RMS: %.2f dBFS, Peak: %.3f", dryRMSDB, peak(phrase))

        for preset in VoiceFXPreset.builtInPresets {
            let (out, _) = runVoiceFX(preset.settings, input: phrase)
            let outRMSDB = rmsDB(out[voicedSlice])
            let outPeak = peak(out)
            let deltaDB = outRMSDB - dryRMSDB
            NSLog("DialAudit Preset '%@': RMS=%.2f dBFS (delta %+.2f dB), Peak=%.3f", preset.name, outRMSDB, deltaDB, outPeak)

            // Every built-in preset must sit within a tight, consistent broadcast loudness window
            // relative to dry voice (no sudden volume drops or clipping spikes when switching presets).
            XCTAssertGreaterThan(deltaDB, -5.0, "Preset '\(preset.name)' is too quiet (\(deltaDB) dB vs dry)")
            XCTAssertLessThan(deltaDB, 5.0, "Preset '\(preset.name)' is too loud (\(deltaDB) dB vs dry)")
            XCTAssertLessThan(outPeak, 1.5, "Preset '\(preset.name)' peak is excessive (\(outPeak))")
        }
    }

    func testGritMacroScalesVocoderWithoutUnexpectedlyEnablingDrive() {
        guard let cyborg = VoiceFXPreset.builtInPresets.first(where: { $0.id == VoiceFXPresetID.sciFiCyborg }) else {
            return XCTFail("Missing Sci-Fi Cyborg preset")
        }
        let boosted = VoiceFXMacros(depth: 0.5, grit: 0.85, space: 0.5, mix: 1.0).applied(to: cyborg.settings)
        XCTAssertFalse(boosted.driveEnabled, "Grit macro should scale existing vocoder/chorus instead of switching on Drive")
        XCTAssertGreaterThan(boosted.robotMix, cyborg.settings.robotMix)

        let zeroed = VoiceFXMacros(depth: 0.5, grit: 0.0, space: 0.5, mix: 1.0).applied(to: cyborg.settings)
        XCTAssertEqual(zeroed.robotMix, 0.0, accuracy: 1e-6)
    }

    func testMacrosScaleEveryBuiltInPresetCleanly() {
        let phrase = makeSyntheticVoicePhrase()
        let voicedSlice = Int(0.40 * sampleRate)..<Int(0.90 * sampleRate)

        for preset in VoiceFXPreset.builtInPresets {
            for macroState in [
                VoiceFXMacros(depth: 0.0, grit: 0.0, space: 0.0, mix: 1.0),
                VoiceFXMacros(depth: 0.5, grit: 0.5, space: 0.5, mix: 1.0),
                VoiceFXMacros(depth: 1.0, grit: 1.0, space: 1.0, mix: 1.0),
                VoiceFXMacros(depth: 0.5, grit: 0.5, space: 0.5, mix: 0.0),
            ] {
                let scaled = macroState.applied(to: preset.settings)
                let (out, _) = runVoiceFX(scaled, input: phrase)
                XCTAssertLessThan(peak(out), 3.0, "Macro extreme blew up on preset '\(preset.name)'")
                if macroState.mix == 0.0 {
                    XCTAssertEqual(
                        differenceRMS(out[voicedSlice], phrase[voicedSlice]),
                        0.0,
                        accuracy: 1e-5,
                        "Global FX Mix 0% must be bit-exact dry on '\(preset.name)'"
                    )
                }
            }
        }
    }
}
