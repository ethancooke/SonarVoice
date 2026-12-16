import Foundation
import Observation

/// Observable state and coordinator hooks for the Voice FX rack, macro deck,
/// character preset library, and 5-second self-check preview (#1–#14).
@MainActor
@Observable
public final class VoiceFXController {
    // MARK: - Observable State

    public private(set) var settings: VoiceFXSettings
    public private(set) var baseSettings: VoiceFXSettings
    public private(set) var macros: VoiceFXMacros
    public private(set) var customPresets: [VoiceFXPreset]
    public private(set) var activePresetID: UUID?

    public var allPresets: [VoiceFXPreset] {
        VoiceFXPreset.builtInPresets + customPresets
    }

    public var activePreset: VoiceFXPreset? {
        guard let activePresetID else { return nil }
        return allPresets.first { $0.id == activePresetID }
    }

    /// True when the current sliders or macros differ from the active preset's saved settings
    /// (ignoring master Voice FX bypass power).
    public var isModifiedFromActivePreset: Bool {
        guard let preset = activePreset else { return false }
        var current = settings
        var authored = preset.settings.clamped()
        current.isEnabled = false
        authored.isEnabled = false
        return current != authored || macros != .neutral
    }

    @ObservationIgnored public var meters: VoiceFXMeterSnapshot = .zero
    public var previewStatus: VoicePreviewStatus = .idle
    public private(set) var isLiveMonitorEnabled: Bool = false
    public var showingSpeakerWarning: Bool = false
    public private(set) var riskySpeakerName: String = "Speakers"

    @ObservationIgnored private var suppressPersistOnHotkeyChange = false

    public var hotkeysEnabled: Bool = false {
        didSet {
            guard oldValue != hotkeysEnabled else { return }
            onHotkeysEnabledChanged?(hotkeysEnabled)
            if !suppressPersistOnHotkeyChange {
                onPersist?()
            }
        }
    }

    // MARK: - Coordinator Hook Closures

    @ObservationIgnored public var onApplySettings: ((VoiceFXSettings) -> Void)?
    @ObservationIgnored public var onPersist: (() -> Void)?
    @ObservationIgnored public var onHotkeysEnabledChanged: ((Bool) -> Void)?
    @ObservationIgnored public var onStartPreviewRecording: (() -> Void)?
    @ObservationIgnored public var onFinishPreviewRecordingEarly: (() -> Void)?
    @ObservationIgnored public var onPlayPreview: (() -> Void)?
    @ObservationIgnored public var onStopPreview: (() -> Void)?
    @ObservationIgnored public var onSetLiveMonitor: ((_ enabled: Bool, _ allowSpeakerOverride: Bool) -> Bool)?
    @ObservationIgnored public var onInspectSpeakerRisk: (() -> (isRisky: Bool, deviceName: String))?

    // MARK: - Initialization & Restoration

    public init(
        initialSettings: VoiceFXSettings = .neutral,
        initialMacros: VoiceFXMacros = .neutral,
        activePresetID: UUID? = nil,
        customPresets: [VoiceFXPreset] = [],
        hotkeysEnabled: Bool = false
    ) {
        let clampedSettings = initialSettings.clamped()
        let clampedMacros = Self.clampMacros(initialMacros)
        self.customPresets = customPresets
        self.activePresetID = activePresetID
        self.macros = clampedMacros
        self.hotkeysEnabled = hotkeysEnabled

        let availablePresets = VoiceFXPreset.builtInPresets + customPresets
        if let activePresetID,
           let preset = availablePresets.first(where: { $0.id == activePresetID }),
           clampedMacros != .neutral {
            var baseline = preset.settings.clamped()
            baseline.isEnabled = clampedSettings.isEnabled
            self.baseSettings = baseline
            self.settings = clampedSettings
        } else if clampedMacros != .neutral {
            self.baseSettings = clampedSettings
            var scaled = clampedMacros.applied(to: clampedSettings)
            scaled.isEnabled = clampedSettings.isEnabled
            self.settings = scaled
        } else {
            self.baseSettings = clampedSettings
            self.settings = clampedSettings
        }
    }

    public func restore(
        settings: VoiceFXSettings,
        macros: VoiceFXMacros,
        activePresetID: UUID?,
        customPresets: [VoiceFXPreset],
        hotkeysEnabled: Bool
    ) {
        let clampedSettings = settings.clamped()
        let clampedMacros = Self.clampMacros(macros)
        self.customPresets = customPresets
        self.activePresetID = activePresetID
        self.macros = clampedMacros

        if let activePresetID,
           let preset = allPresets.first(where: { $0.id == activePresetID }),
           clampedMacros != .neutral {
            var baseline = preset.settings.clamped()
            baseline.isEnabled = clampedSettings.isEnabled
            self.baseSettings = baseline
        } else {
            self.baseSettings = clampedSettings
        }
        self.settings = clampedSettings

        suppressPersistOnHotkeyChange = true
        self.hotkeysEnabled = hotkeysEnabled
        suppressPersistOnHotkeyChange = false

        onApplySettings?(self.settings)
    }

    // MARK: - Rack Power & Presets

    public func setEnabled(_ enabled: Bool) {
        settings.isEnabled = enabled
        baseSettings.isEnabled = enabled
        onApplySettings?(settings)
        onPersist?()
    }

    public func selectPreset(id: UUID) {
        guard let preset = allPresets.first(where: { $0.id == id }) else { return }
        var next = preset.settings.clamped()
        next.isEnabled = true
        macros = .neutral
        baseSettings = next
        settings = next
        activePresetID = id
        onApplySettings?(settings)
        onPersist?()
    }

    public func selectPresetSlot(_ slotIndex: Int) {
        let presets = allPresets
        guard presets.indices.contains(slotIndex) else { return }
        selectPreset(id: presets[slotIndex].id)
    }

    // MARK: - Macro Deck & Direct Module Edits

    public func updateMacros(_ next: VoiceFXMacros, persist: Bool) {
        let clampedMacros = Self.clampMacros(next)
        macros = clampedMacros
        var scaled = clampedMacros.applied(to: baseSettings)
        scaled.isEnabled = baseSettings.isEnabled
        settings = scaled
        onApplySettings?(settings)
        if persist {
            onPersist?()
        }
    }

    public func resetMacros() {
        macros = .neutral
        settings = baseSettings
        onApplySettings?(settings)
        onPersist?()
    }

    public func mutateSettings(persist: Bool = true, _ transform: (inout VoiceFXSettings) -> Void) {
        var next = settings
        transform(&next)
        let clamped = next.clamped()
        settings = clamped
        baseSettings = clamped
        macros = .neutral
        onApplySettings?(settings)
        if persist {
            onPersist?()
        }
    }

    /// Switches the reverb room style and snaps Decay, Damping, and Mix sliders
    /// to that room's acoustic defaults so the sliders visibly match the chosen room.
    public func selectReverbStyle(_ style: VoiceReverbStyle) {
        mutateSettings { next in
            next.reverbStyle = style
            next.reverbDecay = style.defaultDecay
            next.reverbDamping = style.defaultDamping
            next.reverbMix = style.defaultMix
        }
    }

    /// Reverts all sliders and macros back to the active preset's saved settings,
    /// preserving the current master Voice FX power toggle.
    public func resetActivePreset() {
        guard let preset = activePreset else { return }
        var next = preset.settings.clamped()
        next.isEnabled = settings.isEnabled
        macros = .neutral
        baseSettings = next
        settings = next
        onApplySettings?(settings)
        onPersist?()
    }

    /// Resets every Voice FX module and macro back to flat neutral defaults while
    /// preserving the master Voice FX power toggle.
    public func resetToNeutral() {
        var next = VoiceFXSettings.neutral
        next.isEnabled = settings.isEnabled
        macros = .neutral
        baseSettings = next
        settings = next
        activePresetID = nil
        onApplySettings?(settings)
        onPersist?()
    }

    public func commitEdits() {
        onPersist?()
    }

    // MARK: - Custom Presets

    @discardableResult
    public func saveCustomPreset(
        name: String,
        tagline: String = "Custom Voice FX preset"
    ) -> VoiceFXPreset? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let trimmedTagline = tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTagline = trimmedTagline.isEmpty ? "Custom Voice FX preset" : trimmedTagline

        let preset = VoiceFXPreset(
            name: trimmedName,
            tagline: effectiveTagline,
            iconName: "person.wave.2.fill",
            settings: settings,
            isBuiltIn: false
        )
        customPresets.append(preset)
        baseSettings = settings
        macros = .neutral
        activePresetID = preset.id
        onPersist?()
        return preset
    }

    public func deleteCustomPreset(id: UUID) {
        guard let index = customPresets.firstIndex(where: { $0.id == id && !$0.isBuiltIn }) else {
            return
        }
        customPresets.remove(at: index)
        if activePresetID == id {
            activePresetID = nil
        }
        onPersist?()
    }

    // MARK: - Preview & Self-Check Loopback (#13)

    public func triggerVoiceCheck() {
        if case .recording = previewStatus {
            onFinishPreviewRecordingEarly?()
        } else {
            onStartPreviewRecording?()
        }
    }

    public func togglePreviewPlayback() {
        switch previewStatus {
        case .playing:
            onStopPreview?()
        case .ready:
            onPlayPreview?()
        case .idle, .recording:
            break
        }
    }

    public func setLiveMonitorRequested(_ requested: Bool) {
        if !requested {
            showingSpeakerWarning = false
            _ = onSetLiveMonitor?(false, false)
            isLiveMonitorEnabled = false
            return
        }

        if let risk = onInspectSpeakerRisk?(), risk.isRisky {
            let trimmed = risk.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            riskySpeakerName = trimmed.isEmpty ? "Speakers" : trimmed
            showingSpeakerWarning = true
            isLiveMonitorEnabled = false
            return
        }

        showingSpeakerWarning = false
        isLiveMonitorEnabled = onSetLiveMonitor?(true, false) ?? true
    }

    public func confirmLiveMonitorOverSpeakers() {
        showingSpeakerWarning = false
        isLiveMonitorEnabled = onSetLiveMonitor?(true, true) ?? true
    }

    public func stopAllMonitoring() {
        showingSpeakerWarning = false
        _ = onSetLiveMonitor?(false, false)
        isLiveMonitorEnabled = false
        onStopPreview?()
        if case .playing(let progress) = previewStatus, progress >= 0 {
            previewStatus = .idle
        } else if case .recording = previewStatus {
            previewStatus = .idle
        }
    }

    // MARK: - Collapsed Card Summaries

    public var pitchCardSummary: String {
        guard settings.pitchEnabled else { return "Off" }
        let sign = settings.pitchSemitones > 0.05 ? "+" : ""
        let pitchStr = String(format: "%@%.1f st", sign, settings.pitchSemitones)
        if settings.subOctaveMix > 0.05 {
            return "\(pitchStr) · Sub \(Int((settings.subOctaveMix * 100).rounded()))%"
        }
        return pitchStr
    }

    public var dynamicsCardSummary: String {
        let count = [settings.gateEnabled, settings.compressorEnabled, settings.deEsserEnabled].filter { $0 }.count
        return count == 0 ? "Off" : "\(count) active"
    }

    public var textureCardSummary: String {
        let count = [
            settings.driveEnabled, settings.robotizeEnabled, settings.ringModEnabled,
            settings.crusherEnabled, settings.chorusEnabled
        ].filter { $0 }.count
        return count == 0 ? "Off" : "\(count) active"
    }

    public var spaceCardSummary: String {
        switch (settings.reverbEnabled, settings.delayEnabled) {
        case (true, true):  "\(settings.reverbStyle.displayName) + Echo"
        case (true, false): settings.reverbStyle.displayName
        case (false, true): "Echo \(Int(settings.delayTimeMs.rounded())) ms"
        case (false, false): "Off"
        }
    }

    // MARK: - Helpers

    private static func clampMacros(_ value: VoiceFXMacros) -> VoiceFXMacros {
        VoiceFXMacros(
            depth: min(max(value.depth, 0.0), 1.0),
            grit: min(max(value.grit, 0.0), 1.0),
            space: min(max(value.space, 0.0), 1.0),
            mix: min(max(value.mix, 0.0), 1.0)
        )
    }
}
