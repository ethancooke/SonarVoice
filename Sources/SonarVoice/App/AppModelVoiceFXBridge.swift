import Foundation
import os.log

/// Bridges `VoiceFXController` (`@MainActor @Observable`), `VoiceFXStore`,
/// `VoiceFXHotkeyManager`, and `AudioEngineProtocol` so `AppModel` stays lean.
@MainActor
final class AppModelVoiceFXBridge {
    let controller: VoiceFXController
    let hotkeys: VoiceFXHotkeyManager
    private let store: VoiceFXStore?
    private weak var engine: AudioEngineProtocol?
    private var telemetryTimer: Timer?
    private var isEngineRunning = false
    private var isVoiceFXTabVisible = false
    private var autoPlayWhenRecordingCompletes = false
    private let logger = Logger(subsystem: "com.sonarvoice.app", category: "VoiceFX")

    init(
        engine: AudioEngineProtocol,
        store: VoiceFXStore? = VoiceFXStore(),
        enableGlobalHotkeys: Bool = true
    ) {
        self.engine = engine
        self.store = store
        self.controller = VoiceFXController()
        self.hotkeys = VoiceFXHotkeyManager()

        wireCallbacks(enableGlobalHotkeys: enableGlobalHotkeys)

        if let saved = store?.load() {
            controller.restore(
                settings: saved.settings,
                macros: saved.macros,
                activePresetID: saved.activePresetID,
                customPresets: saved.customPresets,
                hotkeysEnabled: saved.hotkeysEnabled
            )
            if enableGlobalHotkeys && saved.hotkeysEnabled {
                hotkeys.setEnabled(true)
            }
        } else {
            engine.applyVoiceFX(controller.settings)
        }
    }

    func handleEngineStateChange(_ state: AudioEngineState) {
        isEngineRunning = (state == .running)
        switch state {
        case .running:
            syncTelemetryPolling()
        case .idle, .starting, .failed:
            stopTelemetryPolling()
            controller.meters = .zero
            if state != .starting {
                controller.stopAllMonitoring()
            }
        }
    }

    func setVoiceFXTabVisible(_ visible: Bool) {
        guard isVoiceFXTabVisible != visible else { return }
        isVoiceFXTabVisible = visible
        syncTelemetryPolling()
    }

    private func syncTelemetryPolling() {
        let previewActive: Bool
        switch controller.previewStatus {
        case .recording, .playing: previewActive = true
        case .idle, .ready:        previewActive = false
        }
        let needsMeters = isEngineRunning && isVoiceFXTabVisible && controller.settings.isEnabled
        if needsMeters || previewActive || autoPlayWhenRecordingCompletes {
            startTelemetryPolling()
        } else {
            stopTelemetryPolling()
            if controller.meters != .zero {
                controller.meters = .zero
            }
        }
    }

    private func wireCallbacks(enableGlobalHotkeys: Bool) {
        controller.onApplySettings = { [weak self] settings in
            guard let self else { return }
            self.engine?.applyVoiceFX(settings)
            self.syncTelemetryPolling()
        }
        controller.onPersist = { [weak self] in
            self?.persistCurrentState()
        }
        controller.onHotkeysEnabledChanged = { [weak self] enabled in
            guard enableGlobalHotkeys else { return }
            self?.hotkeys.setEnabled(enabled)
        }
        controller.onStartPreviewRecording = { [weak self] in
            guard let self, let engine = self.engine else { return }
            if engine.state != .running && engine.state != .starting {
                engine.start()
            }
            self.autoPlayWhenRecordingCompletes = true
            engine.startVoicePreviewRecording(durationSeconds: VoicePreviewRecorder.maxDurationSeconds)
            self.startTelemetryPolling()
            self.pollTelemetry()
        }
        controller.onFinishPreviewRecordingEarly = { [weak self] in
            guard let self else { return }
            self.autoPlayWhenRecordingCompletes = true
            self.engine?.finishVoicePreviewRecordingEarly()
            self.pollTelemetry()
        }
        controller.onPlayPreview = { [weak self] in
            guard let self else { return }
            _ = self.engine?.startVoicePreviewPlayback()
            self.startTelemetryPolling()
            self.pollTelemetry()
        }
        controller.onStopPreview = { [weak self] in
            guard let self else { return }
            self.engine?.stopVoicePreviewPlayback()
            self.pollTelemetry()
        }
        controller.onSetLiveMonitor = { [weak self] enabled, allowSpeakerOverride in
            self?.engine?.setVoiceLiveMonitorEnabled(enabled, allowSpeakerOverride: allowSpeakerOverride) ?? false
        }
        controller.onInspectSpeakerRisk = { [weak self] in
            guard let safety = self?.engine?.inspectOutputRouteSafety() else {
                return (false, "Headphones")
            }
            switch safety {
            case .riskyBuiltInSpeakers(let name):
                return (true, name)
            case .safeHeadphonesOrExternal(let name):
                return (false, name)
            case .unknown:
                return (false, "Output")
            }
        }
        hotkeys.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .toggleVoiceFX:
                self.controller.setEnabled(!self.controller.settings.isEnabled)
            case .triggerVoiceCheck:
                self.controller.triggerVoiceCheck()
            case .selectPresetSlot(let slot):
                self.controller.selectPresetSlot(slot)
            }
        }
    }

    private func persistCurrentState() {
        guard let store else { return }
        let snapshot = PersistedVoiceFXState(
            settings: controller.settings,
            macros: controller.macros,
            activePresetID: controller.activePresetID,
            customPresets: controller.customPresets,
            hotkeysEnabled: controller.hotkeysEnabled
        )
        do {
            try store.save(snapshot)
        } catch {
            logger.error("Failed to save VoiceFX state: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func startTelemetryPolling() {
        guard telemetryTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 10.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollTelemetry()
            }
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .default)
        telemetryTimer = timer
    }

    private func stopTelemetryPolling() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    private func pollTelemetry() {
        guard let engine else { return }
        if isEngineRunning && isVoiceFXTabVisible && controller.settings.isEnabled {
            let raw = engine.latestVoiceFXMeters()
            let quantized = VoiceFXMeterSnapshot(
                gateReductionDB: (raw.gateReductionDB * 10.0).rounded() / 10.0,
                compressorReductionDB: (raw.compressorReductionDB * 10.0).rounded() / 10.0,
                deEsserReductionDB: (raw.deEsserReductionDB * 10.0).rounded() / 10.0,
                detectedPitchHz: raw.detectedPitchHz.rounded()
            )
            if controller.meters != quantized {
                controller.meters = quantized
            }
        } else if controller.meters != .zero {
            controller.meters = .zero
        }
        let status = engine.voicePreviewStatus()
        if controller.previewStatus != status {
            controller.previewStatus = status
        }
        if autoPlayWhenRecordingCompletes, case .ready = status {
            autoPlayWhenRecordingCompletes = false
            if engine.startVoicePreviewPlayback() {
                controller.previewStatus = engine.voicePreviewStatus()
            }
        }
        syncTelemetryPolling()
    }
}
