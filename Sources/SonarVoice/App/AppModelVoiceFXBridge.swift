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
        switch state {
        case .running:
            startTelemetryPolling()
        case .idle, .starting, .failed:
            stopTelemetryPolling()
            controller.meters = .zero
            if state != .starting {
                controller.stopAllMonitoring()
            }
        }
    }

    private func wireCallbacks(enableGlobalHotkeys: Bool) {
        controller.onApplySettings = { [weak self] settings in
            self?.engine?.applyVoiceFX(settings)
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
        let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollTelemetry()
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        telemetryTimer = timer
    }

    private func stopTelemetryPolling() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    private func pollTelemetry() {
        guard let engine else { return }
        let meters = controller.settings.isEnabled ? engine.latestVoiceFXMeters() : .zero
        if controller.meters != meters {
            controller.meters = meters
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
    }
}
