import AppKit
import SonarVoiceShared
import SwiftUI
import XCTest
@testable import SonarVoice

@MainActor
final class VoiceFXControllerTests: XCTestCase {

    func testSelectBuiltInPresetsEnablesVoiceFXResetsMacrosAndNotifiesHooks() {
        let controller = VoiceFXController()
        var appliedSnapshots: [VoiceFXSettings] = []
        var persistCount = 0

        controller.onApplySettings = { appliedSnapshots.append($0) }
        controller.onPersist = { persistCount += 1 }

        // Start with non-neutral macros to confirm preset selection resets them.
        controller.updateMacros(VoiceFXMacros(depth: 0.9, grit: 0.8, space: 0.7, mix: 0.5), persist: false)
        appliedSnapshots.removeAll()

        controller.selectPreset(id: VoiceFXPresetID.ancientDragon)

        XCTAssertTrue(controller.settings.isEnabled)
        XCTAssertEqual(controller.activePresetID, VoiceFXPresetID.ancientDragon)
        XCTAssertEqual(controller.activePreset?.name, "Ancient Dragon")
        XCTAssertEqual(controller.macros, .neutral)
        XCTAssertEqual(controller.settings.pitchSemitones, -4.5, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.formantShiftSemitones, -6.0, accuracy: 1e-6)
        XCTAssertEqual(controller.baseSettings, controller.settings)
        XCTAssertEqual(appliedSnapshots.count, 1)
        XCTAssertEqual(appliedSnapshots.last, controller.settings)
        XCTAssertEqual(persistCount, 1)

        controller.selectPreset(id: VoiceFXPresetID.sciFiCyborg)
        XCTAssertTrue(controller.settings.isEnabled)
        XCTAssertTrue(controller.settings.robotizeEnabled)
        XCTAssertEqual(controller.activePresetID, VoiceFXPresetID.sciFiCyborg)
        XCTAssertEqual(controller.macros, .neutral)
        XCTAssertEqual(appliedSnapshots.count, 2)
        XCTAssertEqual(persistCount, 2)
    }

    func testUpdateMacrosScalesParametersAndPersistsOnlyOnRelease() {
        let controller = VoiceFXController()
        controller.selectPreset(id: VoiceFXPresetID.ancientDragon)

        var appliedCount = 0
        var persistCount = 0
        controller.onApplySettings = { _ in appliedCount += 1 }
        controller.onPersist = { persistCount += 1 }

        let baseline = controller.baseSettings

        // Drag tick (persist: false) scales pitch, drive, reverb, and globalMix without persisting.
        let dragged = VoiceFXMacros(depth: 0.75, grit: 0.75, space: 0.75, mix: 0.60)
        controller.updateMacros(dragged, persist: false)

        XCTAssertEqual(appliedCount, 1)
        XCTAssertEqual(persistCount, 0)
        XCTAssertEqual(controller.settings.pitchSemitones, baseline.pitchSemitones * 1.5, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.driveAmount, baseline.driveAmount * 1.5, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.reverbMix, baseline.reverbMix * 1.5, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.globalMix, 0.60, accuracy: 1e-6)
        XCTAssertTrue(controller.settings.isEnabled)

        // Release tick (persist: true) writes to persistence.
        controller.updateMacros(dragged, persist: true)
        XCTAssertEqual(appliedCount, 2)
        XCTAssertEqual(persistCount, 1)

        // Reset macros restores the authored preset baseline.
        controller.resetMacros()
        XCTAssertEqual(controller.macros, .neutral)
        XCTAssertEqual(controller.settings, baseline)
        XCTAssertEqual(persistCount, 2)
    }

    func testMutateSettingsClampsValuesSyncsBaseSettingsAndResetsMacros() {
        let controller = VoiceFXController()
        controller.selectPreset(id: VoiceFXPresetID.ancientDragon)
        controller.updateMacros(VoiceFXMacros(depth: 0.85, grit: 0.25, space: 0.9, mix: 0.7), persist: false)

        var persistCount = 0
        var lastApplied: VoiceFXSettings?
        controller.onApplySettings = { lastApplied = $0 }
        controller.onPersist = { persistCount += 1 }

        controller.mutateSettings(persist: true) { settings in
            settings.pitchSemitones = -99.0        // should clamp to -12.0
            settings.downsampleFactor = 64         // should clamp to 16
            settings.reverbMix = 2.0               // should clamp to 0.75
            settings.ringModEnabled = true
            settings.ringModFrequencyHz = 120.0
        }

        XCTAssertEqual(controller.settings.pitchSemitones, -12.0, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.downsampleFactor, 16)
        XCTAssertEqual(controller.settings.reverbMix, 0.75, accuracy: 1e-6)
        XCTAssertTrue(controller.settings.ringModEnabled)
        XCTAssertEqual(controller.settings.ringModFrequencyHz, 120.0, accuracy: 1e-6)
        XCTAssertEqual(controller.baseSettings, controller.settings)
        XCTAssertEqual(controller.macros, .neutral)
        XCTAssertEqual(lastApplied, controller.settings)
        XCTAssertEqual(persistCount, 1)
    }

    func testCustomPresetSaveAndDeleteLifecycle() {
        let controller = VoiceFXController()
        controller.selectPreset(id: VoiceFXPresetID.caveGiant)

        var persistCount = 0
        controller.onPersist = { persistCount += 1 }

        // Blank names are rejected cleanly.
        XCTAssertNil(controller.saveCustomPreset(name: "   \n  "))
        XCTAssertTrue(controller.customPresets.isEmpty)
        XCTAssertEqual(persistCount, 0)

        let builtInCount = VoiceFXPreset.builtInPresets.count
        let saved = controller.saveCustomPreset(name: "  Boss Raid Voice  ", tagline: "  Custom dragon raid  ")

        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.name, "Boss Raid Voice")
        XCTAssertEqual(saved?.tagline, "Custom dragon raid")
        XCTAssertEqual(saved?.isBuiltIn, false)
        XCTAssertEqual(saved?.iconName, "person.wave.2.fill")
        XCTAssertEqual(controller.customPresets.count, 1)
        XCTAssertEqual(controller.allPresets.count, builtInCount + 1)
        XCTAssertEqual(controller.activePresetID, saved?.id)
        XCTAssertEqual(persistCount, 1)

        // Built-in presets cannot be deleted via deleteCustomPreset.
        controller.deleteCustomPreset(id: VoiceFXPresetID.ancientDragon)
        XCTAssertEqual(controller.customPresets.count, 1)
        XCTAssertEqual(persistCount, 1)

        // Deleting the active custom preset clears activePresetID cleanly and persists.
        if let savedID = saved?.id {
            controller.deleteCustomPreset(id: savedID)
        }
        XCTAssertTrue(controller.customPresets.isEmpty)
        XCTAssertNil(controller.activePresetID)
        XCTAssertNil(controller.activePreset)
        XCTAssertEqual(persistCount, 2)
    }

    func testLiveMonitorBlocksRiskySpeakersUntilConfirmed() {
        let controller = VoiceFXController()
        var monitorCalls: [(enabled: Bool, override: Bool)] = []

        controller.onInspectSpeakerRisk = {
            (isRisky: true, deviceName: "MacBook Pro Speakers")
        }
        controller.onSetLiveMonitor = { enabled, allowOverride in
            monitorCalls.append((enabled, allowOverride))
            return enabled
        }

        // Requesting live monitor over open speakers must pause for user confirmation.
        controller.setLiveMonitorRequested(true)
        XCTAssertFalse(controller.isLiveMonitorEnabled)
        XCTAssertTrue(controller.showingSpeakerWarning)
        XCTAssertEqual(controller.riskySpeakerName, "MacBook Pro Speakers")
        XCTAssertTrue(monitorCalls.isEmpty)

        // Confirming speaker override enables monitoring with allowSpeakerOverride == true.
        controller.confirmLiveMonitorOverSpeakers()
        XCTAssertFalse(controller.showingSpeakerWarning)
        XCTAssertTrue(controller.isLiveMonitorEnabled)
        XCTAssertEqual(monitorCalls.count, 1)
        XCTAssertEqual(monitorCalls.first?.enabled, true)
        XCTAssertEqual(monitorCalls.first?.override, true)

        // Turning off live monitor resets state cleanly.
        controller.setLiveMonitorRequested(false)
        XCTAssertFalse(controller.isLiveMonitorEnabled)
        XCTAssertEqual(monitorCalls.count, 2)
        XCTAssertEqual(monitorCalls.last?.enabled, false)
        XCTAssertEqual(monitorCalls.last?.override, false)
    }

    func testPreviewControlsHotkeysAndSlotSelection() {
        let controller = VoiceFXController()
        var startRecordCalls = 0
        var finishEarlyCalls = 0
        var playCalls = 0
        var stopCalls = 0
        var hotkeyStates: [Bool] = []
        var persistCount = 0

        controller.onStartPreviewRecording = { startRecordCalls += 1 }
        controller.onFinishPreviewRecordingEarly = { finishEarlyCalls += 1 }
        controller.onPlayPreview = { playCalls += 1 }
        controller.onStopPreview = { stopCalls += 1 }
        controller.onHotkeysEnabledChanged = { hotkeyStates.append($0) }
        controller.onPersist = { persistCount += 1 }

        controller.triggerVoiceCheck()
        XCTAssertEqual(startRecordCalls, 1)

        controller.previewStatus = .recording(progress: 0.4)
        controller.triggerVoiceCheck()
        XCTAssertEqual(finishEarlyCalls, 1)

        controller.previewStatus = .ready(durationSeconds: 5.0)
        controller.togglePreviewPlayback()
        XCTAssertEqual(playCalls, 1)

        controller.previewStatus = .playing(progress: 0.5)
        controller.togglePreviewPlayback()
        XCTAssertEqual(stopCalls, 1)

        controller.hotkeysEnabled = true
        XCTAssertEqual(hotkeyStates, [true])
        XCTAssertEqual(persistCount, 1)

        controller.selectPresetSlot(1)
        XCTAssertEqual(controller.activePresetID, VoiceFXPreset.builtInPresets[1].id)
    }

    func testSelectReverbStyleUpdatesSlidersToRoomDefaults() {
        let controller = VoiceFXController()
        controller.selectPreset(id: VoiceFXPresetID.caveGiant)

        controller.selectReverbStyle(.smallRoom)
        XCTAssertEqual(controller.settings.reverbStyle, .smallRoom)
        XCTAssertEqual(controller.settings.reverbDecay, VoiceReverbStyle.smallRoom.defaultDecay, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.reverbDamping, VoiceReverbStyle.smallRoom.defaultDamping, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.reverbMix, VoiceReverbStyle.smallRoom.defaultMix, accuracy: 1e-6)

        controller.selectReverbStyle(.cathedral)
        XCTAssertEqual(controller.settings.reverbStyle, .cathedral)
        XCTAssertEqual(controller.settings.reverbDecay, VoiceReverbStyle.cathedral.defaultDecay, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.reverbDamping, VoiceReverbStyle.cathedral.defaultDamping, accuracy: 1e-6)
        XCTAssertEqual(controller.settings.reverbMix, VoiceReverbStyle.cathedral.defaultMix, accuracy: 1e-6)
        XCTAssertNotEqual(controller.settings.reverbDecay, VoiceReverbStyle.smallRoom.defaultDecay)
        XCTAssertNotEqual(controller.settings.reverbDamping, VoiceReverbStyle.smallRoom.defaultDamping)
        XCTAssertNotEqual(controller.settings.reverbMix, VoiceReverbStyle.smallRoom.defaultMix)
    }

    func testResetActivePresetAndResetToNeutral() {
        let controller = VoiceFXController()
        controller.selectPreset(id: VoiceFXPresetID.caveGiant)
        XCTAssertFalse(controller.isModifiedFromActivePreset)

        let authored = controller.settings
        controller.mutateSettings { $0.pitchSemitones = -2.0; $0.reverbMix = 0.7 }
        XCTAssertTrue(controller.isModifiedFromActivePreset)

        controller.resetActivePreset()
        XCTAssertFalse(controller.isModifiedFromActivePreset)
        XCTAssertEqual(controller.settings, authored)
        XCTAssertEqual(controller.activePresetID, VoiceFXPresetID.caveGiant)

        controller.resetToNeutral()
        XCTAssertNil(controller.activePresetID)
        XCTAssertFalse(controller.isModifiedFromActivePreset)
        XCTAssertTrue(controller.settings.isEnabled)
        XCTAssertFalse(controller.settings.pitchEnabled)
        XCTAssertFalse(controller.settings.reverbEnabled)
        XCTAssertEqual(controller.macros, .neutral)
    }

    func testTabSwitchBetweenParametricEQAndVoiceFXIsFast() {
        let model = AppModel(
            audioEngine: TabBenchMockEngine(),
            profileManager: ProfileManager(store: nil)
        )
        let hosting = NSHostingView(rootView: ContentView().environment(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 980, height: 640)
        hosting.layoutSubtreeIfNeeded()

        // Warm up once, then measure steady-state tab switching speed.
        model.selectedTab = .voiceFX
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        hosting.layoutSubtreeIfNeeded()
        model.selectedTab = .parametricEQ
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        hosting.layoutSubtreeIfNeeded()

        let t0 = CFAbsoluteTimeGetCurrent()
        model.selectedTab = .voiceFX
        hosting.layoutSubtreeIfNeeded()
        let toVoiceFXMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        let t1 = CFAbsoluteTimeGetCurrent()
        model.selectedTab = .parametricEQ
        hosting.layoutSubtreeIfNeeded()
        let toEQMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0

        NSLog("TabSwitchBenchmark: toVoiceFX=%.2f ms, toEQ=%.2f ms", toVoiceFXMs, toEQMs)
        // Sanity bound: switching tabs must remain snappy (< 120 ms even in Debug).
        XCTAssertLessThan(toVoiceFXMs, 120.0, "Switching to Voice FX took \(toVoiceFXMs) ms")
        XCTAssertLessThan(toEQMs, 120.0, "Switching to Parametric EQ took \(toEQMs) ms")
    }
}

private final class TabBenchMockEngine: AudioEngineProtocol {
    var state: AudioEngineState = .idle
    var onStateChange: ((AudioEngineState) -> Void)?
    var virtualMicStatus: VirtualMicSinkStatus = .idle
    var onVirtualMicStatusChange: ((VirtualMicSinkStatus) -> Void)?
    var onSpectrum: (([Float], [Float]) -> Void)?
    func setSpectrumEnabled(_ enabled: Bool) {}
    func start() {}
    func stop() {}
    func setBypass(_ bypassed: Bool) {}
    func setPreamp(_ db: Double) {}
    func setOutputGain(_ db: Double) {}
    func setLimiterEnabled(_ enabled: Bool) {}
    func loadProfile(_ profile: EQProfile) {}
    func selectInputDevice(uid: String?) {}
    func setInputChannelMode(_ mode: InputChannelMode) {}
    func setVirtualMicChannelMode(_ mode: VirtualMicChannelMode) {}
    func latestInputPeakLinear() -> Float { 0 }
    func inputClipLatched() -> Bool { false }
    func clearInputClipLatch() {}
    func latestOutputPeakLinear() -> Float { 0 }
    func outputClipLatched() -> Bool { false }
    func clearOutputClipLatch() {}
    func inputActivity() -> AudioInputActivity { AudioInputActivity(renderCycles: 0, signalCycles: 0) }
}
