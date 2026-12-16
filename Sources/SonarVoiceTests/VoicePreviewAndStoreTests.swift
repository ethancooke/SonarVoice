import XCTest
import CoreAudio
@testable import SonarVoice

final class VoicePreviewAndStoreTests: XCTestCase {

    // MARK: - VoicePreviewRecorder 5s Capture & Early Stop

    func testLockFreeFiveSecondCaptureProgressesAndAutoStopsAtTarget() {
        let recorder = VoicePreviewRecorder(maxSampleRate: 96_000)
        defer { recorder.shutdown() }

        XCTAssertEqual(recorder.currentStatus(), .idle)
        XCTAssertFalse(recorder.hasRecordedClip)
        XCTAssertTrue(recorder.recordedClipSamples().samples.isEmpty)

        let sampleRate = 48_000.0
        let totalTargetFrames = 240_000 // 5.0 * 48_000
        let chunkSize = 4_800           // 100 ms chunks (50 chunks total)

        recorder.startRecording(durationSeconds: 5.0, currentSampleRate: sampleRate)
        XCTAssertEqual(recorder.currentStatus(), .recording(progress: 0.0))
        XCTAssertFalse(recorder.hasRecordedClip)

        var expected = [Float32]()
        expected.reserveCapacity(totalTargetFrames)

        // Feed 25 chunks (2.5 seconds -> 50% progress).
        for chunkIndex in 0..<25 {
            var chunk = [Float32](repeating: 0, count: chunkSize)
            for i in 0..<chunkSize {
                let globalIndex = chunkIndex * chunkSize + i
                chunk[i] = sin(Float32(globalIndex) * 0.01) * 0.75
            }
            expected.append(contentsOf: chunk)
            chunk.withUnsafeBufferPointer { buf in
                recorder.captureProcessedMono(buf.baseAddress!, count: chunkSize, sampleRate: sampleRate)
            }
        }

        if case .recording(let progress) = recorder.currentStatus() {
            XCTAssertEqual(progress, 0.5, accuracy: 1e-6)
        } else {
            XCTFail("Expected .recording(progress: 0.5), got \(recorder.currentStatus())")
        }
        XCTAssertFalse(recorder.hasRecordedClip)
        XCTAssertTrue(recorder.recordedClipSamples().samples.isEmpty)

        // Feed remaining 25 chunks, with extra trailing frames on the final call to verify exact cutoff.
        for chunkIndex in 25..<49 {
            var chunk = [Float32](repeating: 0, count: chunkSize)
            for i in 0..<chunkSize {
                let globalIndex = chunkIndex * chunkSize + i
                chunk[i] = sin(Float32(globalIndex) * 0.01) * 0.75
            }
            expected.append(contentsOf: chunk)
            chunk.withUnsafeBufferPointer { buf in
                recorder.captureProcessedMono(buf.baseAddress!, count: chunkSize, sampleRate: sampleRate)
            }
        }

        // Last chunk includes 1,000 extra frames past the 5.0s boundary; excess must be ignored.
        let oversizedFinalCount = chunkSize + 1_000
        var finalChunk = [Float32](repeating: 0.99, count: oversizedFinalCount)
        for i in 0..<chunkSize {
            let globalIndex = 49 * chunkSize + i
            finalChunk[i] = sin(Float32(globalIndex) * 0.01) * 0.75
        }
        expected.append(contentsOf: finalChunk.prefix(chunkSize))

        finalChunk.withUnsafeBufferPointer { buf in
            recorder.captureProcessedMono(buf.baseAddress!, count: oversizedFinalCount, sampleRate: sampleRate)
        }

        // Subsequent audio callbacks after auto-stop must not overwrite or append.
        let trailingNoise = [Float32](repeating: -0.5, count: 512)
        trailingNoise.withUnsafeBufferPointer { buf in
            recorder.captureProcessedMono(buf.baseAddress!, count: trailingNoise.count, sampleRate: sampleRate)
        }

        XCTAssertTrue(recorder.hasRecordedClip)
        if case .ready(let duration) = recorder.currentStatus() {
            XCTAssertEqual(duration, 5.0, accuracy: 1e-6)
        } else {
            XCTFail("Expected .ready(durationSeconds: 5.0), got \(recorder.currentStatus())")
        }

        let captured = recorder.recordedClipSamples()
        XCTAssertEqual(captured.sampleRate, sampleRate, accuracy: 1e-6)
        XCTAssertEqual(captured.samples.count, totalTargetFrames)
        XCTAssertEqual(captured.samples, expected)
    }

    func testFinishRecordingEarlyTransitionsToReadyAndStopsCapture() {
        let recorder = VoicePreviewRecorder(maxSampleRate: 48_000)
        defer { recorder.shutdown() }

        recorder.startRecording(durationSeconds: 5.0, currentSampleRate: 48_000)

        let capturedInput = (0..<12_000).map { Float32($0 % 97) / 97.0 - 0.5 }
        capturedInput.withUnsafeBufferPointer { buf in
            recorder.captureProcessedMono(buf.baseAddress!, count: capturedInput.count, sampleRate: 48_000)
        }

        if case .recording(let progress) = recorder.currentStatus() {
            XCTAssertEqual(progress, 0.05, accuracy: 1e-6)
        } else {
            XCTFail("Expected .recording before early finish")
        }

        recorder.finishRecordingEarly()

        // Additional audio arriving after finishRecordingEarly() must be ignored.
        let extra = [Float32](repeating: 0.42, count: 4_000)
        extra.withUnsafeBufferPointer { buf in
            recorder.captureProcessedMono(buf.baseAddress!, count: extra.count, sampleRate: 48_000)
        }

        XCTAssertTrue(recorder.hasRecordedClip)
        if case .ready(let duration) = recorder.currentStatus() {
            XCTAssertEqual(duration, 0.25, accuracy: 1e-6)
        } else {
            XCTFail("Expected .ready(durationSeconds: 0.25), got \(recorder.currentStatus())")
        }

        let result = recorder.recordedClipSamples()
        XCTAssertEqual(result.samples, capturedInput)
        XCTAssertEqual(result.sampleRate, 48_000)
    }

    func testCaptureAdaptsToActualIOSampleRateOnFirstBuffer() {
        let recorder = VoicePreviewRecorder(maxSampleRate: 96_000)
        defer { recorder.shutdown() }

        // Start with default 48 kHz estimate, then deliver 44.1 kHz HAL callbacks for 1.0s.
        recorder.startRecording(durationSeconds: 1.0, currentSampleRate: 48_000)
        let input = [Float32](repeating: 0.25, count: 44_100)
        input.withUnsafeBufferPointer { buf in
            recorder.captureProcessedMono(buf.baseAddress!, count: input.count, sampleRate: 44_100)
        }

        XCTAssertTrue(recorder.hasRecordedClip)
        let recorded = recorder.recordedClipSamples()
        XCTAssertEqual(recorded.sampleRate, 44_100, accuracy: 1e-6)
        XCTAssertEqual(recorded.samples.count, 44_100)
        XCTAssertEqual(recorder.currentStatus(), .ready(durationSeconds: 1.0))
    }

    func testOutputRouteSafetyClassification() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn
        let usb = kAudioDeviceTransportTypeUSB
        let bluetooth = kAudioDeviceTransportTypeBluetooth
        let hdpnFourCC: UInt32 = 0x6864_706E // 'hdpn'
        let ispkFourCC: UInt32 = 0x6973_706B // 'ispk'

        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: "MacBook Pro Speakers",
                transportType: builtIn,
                outputDataSource: ispkFourCC
            ),
            .riskyBuiltInSpeakers(deviceName: "MacBook Pro Speakers")
        )
        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: "Built-in Output",
                transportType: builtIn,
                outputDataSource: hdpnFourCC
            ),
            .safeHeadphonesOrExternal(deviceName: "Built-in Output")
        )
        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: "External Headphones",
                transportType: builtIn,
                outputDataSource: nil
            ),
            .safeHeadphonesOrExternal(deviceName: "External Headphones")
        )
        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: "Scarlett 2i2 USB",
                transportType: usb,
                outputDataSource: nil
            ),
            .safeHeadphonesOrExternal(deviceName: "Scarlett 2i2 USB")
        )
        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: "AirPods Pro",
                transportType: bluetooth,
                outputDataSource: nil
            ),
            .safeHeadphonesOrExternal(deviceName: "AirPods Pro")
        )
        XCTAssertEqual(
            VoicePreviewRecorder.classifyOutputRoute(
                deviceName: nil,
                transportType: nil,
                outputDataSource: nil
            ),
            .unknown
        )

        // Host CoreAudio inspection smoke check (must return a valid enum case without crashing).
        let liveSafety = VoicePreviewRecorder.inspectDefaultOutputSafety()
        switch liveSafety {
        case .safeHeadphonesOrExternal(let name), .riskyBuiltInSpeakers(let name):
            XCTAssertFalse(name.isEmpty)
        case .unknown:
            break
        }
    }

    // MARK: - VoiceFXStore Persistence Round-Trip

    func testVoiceFXStoreSaveAndLoadRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonarVoiceFXStoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = VoiceFXStore(directory: tempDir)
        XCTAssertNil(store.load())

        let customPresetID = UUID()
        let customSettings = VoiceFXSettings(
            isEnabled: true,
            globalMix: 0.85,
            gateEnabled: true,
            gateThresholdDB: -44.0,
            pitchEnabled: true,
            pitchSemitones: -5.5,
            formantShiftSemitones: -6.5,
            subOctaveMix: 0.50,
            harmonySemitones: -7.0,
            harmonyMix: 0.20,
            driveEnabled: true,
            driveAmount: 0.38,
            driveTone: -0.35,
            compressorEnabled: true,
            deEsserEnabled: true,
            reverbEnabled: true,
            reverbStyle: .cathedral,
            reverbDecay: 0.76,
            reverbDamping: 0.55,
            reverbMix: 0.28,
            delayEnabled: true,
            delayTimeMs: 165.0,
            delayFeedback: 0.24,
            delayMix: 0.15
        )
        let customPreset = VoiceFXPreset(
            id: customPresetID,
            name: "Obsidian Wyrm",
            tagline: "Custom dungeon boss preset",
            iconName: "flame.circle.fill",
            settings: customSettings,
            isBuiltIn: false
        )
        let persisted = PersistedVoiceFXState(
            settings: customSettings,
            macros: VoiceFXMacros(depth: 0.72, grit: 0.64, space: 0.58, mix: 0.85),
            activePresetID: customPresetID,
            customPresets: [customPreset],
            hotkeysEnabled: true
        )

        try store.save(persisted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.stateFileURL.path))

        let reloadedStore = VoiceFXStore(directory: tempDir)
        let loaded = try XCTUnwrap(reloadedStore.load())
        XCTAssertEqual(loaded, persisted)
        XCTAssertEqual(loaded.customPresets.first?.name, "Obsidian Wyrm")
        XCTAssertTrue(loaded.hotkeysEnabled)
    }

    func testVoiceFXStoreReturnsNilOnCorruptJSON() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonarVoiceFXStoreCorrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = VoiceFXStore(directory: tempDir)
        try Data("not-valid-json".utf8).write(to: store.stateFileURL)
        XCTAssertNil(store.load())
    }

    // MARK: - VoiceFXMacros Scaling Behavior

    func testVoiceFXMacrosCenterDoublingClampingAndZeroing() throws {
        let dragon = try XCTUnwrap(
            VoiceFXPreset.builtInPresets.first { $0.id == VoiceFXPresetID.ancientDragon }
        ).settings

        // 0.5 across depth/grit/space preserves the authored preset parameters.
        let center = VoiceFXMacros(depth: 0.5, grit: 0.5, space: 0.5, mix: dragon.globalMix)
        let preserved = center.applied(to: dragon)
        XCTAssertEqual(preserved, dragon.clamped())

        // 1.0 doubles depth/grit/space and clamps safely within valid DSP bounds.
        let maxed = VoiceFXMacros(depth: 1.0, grit: 1.0, space: 1.0, mix: 0.9).applied(to: dragon)
        XCTAssertEqual(maxed.pitchSemitones, max(dragon.pitchSemitones * 2.0, -12.0), accuracy: 1e-6)
        XCTAssertEqual(maxed.formantShiftSemitones, max(dragon.formantShiftSemitones * 2.0, -12.0), accuracy: 1e-6)
        XCTAssertEqual(maxed.subOctaveMix, min(dragon.subOctaveMix * 2.0, 1.0), accuracy: 1e-6)
        XCTAssertEqual(maxed.harmonyMix, min(dragon.harmonyMix * 2.0, 1.0), accuracy: 1e-6)
        XCTAssertEqual(maxed.driveAmount, min(dragon.driveAmount * 2.0, 1.0), accuracy: 1e-6)
        XCTAssertEqual(maxed.reverbMix, min(dragon.reverbMix * 2.0, 0.75), accuracy: 1e-6)
        XCTAssertEqual(maxed.globalMix, 0.9, accuracy: 1e-6)

        // Test upper clamping when doubling exceeds domain ceilings.
        var extremeBase = dragon
        extremeBase.pitchSemitones = -9.0
        extremeBase.driveAmount = 0.8
        extremeBase.reverbMix = 0.6
        extremeBase.delayEnabled = true
        extremeBase.delayMix = 0.5
        let clampedMax = VoiceFXMacros(depth: 1.0, grit: 1.0, space: 1.0, mix: 1.0).applied(to: extremeBase)
        XCTAssertEqual(clampedMax.pitchSemitones, -12.0, accuracy: 1e-6)
        XCTAssertEqual(clampedMax.driveAmount, 1.0, accuracy: 1e-6)
        XCTAssertEqual(clampedMax.reverbMix, 0.75, accuracy: 1e-6)
        XCTAssertEqual(clampedMax.delayMix, 0.65, accuracy: 1e-6)

        // 0.0 zeroes depth/grit/space amounts.
        let zeroed = VoiceFXMacros(depth: 0.0, grit: 0.0, space: 0.0, mix: 0.4).applied(to: extremeBase)
        XCTAssertEqual(zeroed.pitchSemitones, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.formantShiftSemitones, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.subOctaveMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.harmonyMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.driveAmount, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.ringModMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.crusherMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.chorusMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.reverbMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.delayMix, 0.0, accuracy: 1e-6)
        XCTAssertEqual(zeroed.globalMix, 0.4, accuracy: 1e-6)
    }

    // MARK: - VoiceFXHotkeyManager Legend & Lifecycle

    @MainActor
    func testHotkeyLegendAndEnableDisableLifecycle() {
        let legend = VoiceFXHotkeyManager.shortcutLegend
        XCTAssertFalse(legend.isEmpty)
        XCTAssertEqual(legend.count, 7)
        XCTAssertEqual(legend.first?.keys, "⌃⌥V")
        XCTAssertTrue(legend.allSatisfy { !$0.keys.isEmpty && !$0.label.isEmpty })

        XCTAssertEqual(VoiceFXHotkeyManager.action(forHotKeyID: 1), .toggleVoiceFX)
        XCTAssertEqual(VoiceFXHotkeyManager.action(forHotKeyID: 2), .triggerVoiceCheck)
        XCTAssertEqual(VoiceFXHotkeyManager.action(forHotKeyID: 3), .selectPresetSlot(0))
        XCTAssertEqual(VoiceFXHotkeyManager.action(forHotKeyID: 7), .selectPresetSlot(4))
        XCTAssertNil(VoiceFXHotkeyManager.action(forHotKeyID: 999))

        let manager = VoiceFXHotkeyManager()
        XCTAssertFalse(manager.isRegistered)

        manager.setEnabled(true)
        // Idempotent second enable call must not crash or double-register.
        manager.setEnabled(true)

        manager.setEnabled(false)
        XCTAssertFalse(manager.isRegistered)

        // Idempotent disable call must be a clean no-op.
        manager.setEnabled(false)
        XCTAssertFalse(manager.isRegistered)
    }
}
