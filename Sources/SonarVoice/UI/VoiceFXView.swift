import SwiftUI

/// Full Voice FX tab UI (#1–#14): character preset switcher, self-check loopback bar,
/// 4-slider macro deck, balanced 2-column masonry DSP rack, global hotkeys footer,
/// and an instant-response docked guidance bar.
public struct VoiceFXView: View {
    private let controller: VoiceFXController
    private let isEngineRunning: Bool
    private let onStartEngine: () -> Void
    private let shortcutLegend: [(keys: String, label: String)]

    @State private var showingSavePresetSheet = false
    @State private var hoverGuide = VoiceFXHoverGuide()

    public init(
        controller: VoiceFXController,
        isEngineRunning: Bool,
        onStartEngine: @escaping () -> Void,
        shortcutLegend: [(keys: String, label: String)] = []
    ) {
        self.controller = controller
        self.isEngineRunning = isEngineRunning
        self.onStartEngine = onStartEngine
        self.shortcutLegend = shortcutLegend
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !isEngineRunning { engineStoppedBanner }
                    VoiceFXHeaderCard(
                        controller: controller,
                        hoverGuide: hoverGuide,
                        showingSavePresetSheet: $showingSavePresetSheet
                    )
                    VoiceFXPreviewBar(controller: controller, hoverGuide: hoverGuide)
                    VoiceFXMacroDeck(controller: controller, hoverGuide: hoverGuide)

                    // Independent 2-column masonry stack prevents row-height gaps
                    // underneath shorter cards (e.g. Pitch/Formant above Texture).
                    HStack(alignment: .top, spacing: 10) {
                        VStack(spacing: 10) {
                            VoiceFXPitchCard(controller: controller, hoverGuide: hoverGuide)
                            VoiceFXTextureCard(controller: controller, hoverGuide: hoverGuide)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 10) {
                            VoiceFXDynamicsCard(controller: controller, hoverGuide: hoverGuide)
                            VoiceFXSpaceCard(controller: controller, hoverGuide: hoverGuide)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    VoiceFXHotkeysFooter(
                        controller: controller,
                        hoverGuide: hoverGuide,
                        shortcutLegend: shortcutLegend
                    )
                }
                .padding(12)
            }

            VoiceFXGuideBar(guide: hoverGuide)
        }
        .sheet(isPresented: $showingSavePresetSheet) {
            SaveVoiceFXPresetSheet(controller: controller)
        }
        .confirmationDialog("Speaker Feedback Warning", isPresented: speakerWarningBinding, titleVisibility: .visible) {
            Button("Enable Anyway (Low Volume)", role: .destructive) { controller.confirmLiveMonitorOverSpeakers() }
            Button("Cancel", role: .cancel) { controller.showingSpeakerWarning = false }
        } message: {
            Text(
                "Current output “\(controller.riskySpeakerName)” looks like open speakers. "
                + "Live mic monitoring without headphones can cause acoustic feedback."
            )
        }
    }

    private var speakerWarningBinding: Binding<Bool> {
        Binding(get: { controller.showingSpeakerWarning }, set: { controller.showingSpeakerWarning = $0 })
    }

    private var engineStoppedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform.slash").foregroundStyle(.orange)
            Text("Audio engine is stopped. Start the engine to hear and transmit Voice FX.").font(.callout)
            Spacer(minLength: 8)
            Button("Start Engine", action: onStartEngine).buttonStyle(.borderedProminent).controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.30), lineWidth: 1))
    }
}

// MARK: - Top Control & Character Preset Bar

private struct FeaturedArchetype: Identifiable {
    let id: UUID
    let shortTitle: String
    let iconName: String

    static let items: [FeaturedArchetype] = [
        FeaturedArchetype(id: VoiceFXPresetID.ancientDragon, shortTitle: "Ancient Dragon", iconName: "flame.fill"),
        FeaturedArchetype(id: VoiceFXPresetID.caveGiant, shortTitle: "Colossal Titan", iconName: "mountain.2.fill"),
        FeaturedArchetype(id: VoiceFXPresetID.deepBaritone, shortTitle: "Trailer Baritone", iconName: "theatermasks.fill"),
        FeaturedArchetype(id: VoiceFXPresetID.sciFiCyborg, shortTitle: "Sci-Fi Cyborg", iconName: "cpu.fill"),
        FeaturedArchetype(id: VoiceFXPresetID.tacticalRadio, shortTitle: "Walkie-Talkie", iconName: "antenna.radiowaves.left.and.right"),
        FeaturedArchetype(id: VoiceFXPresetID.cleanStudio, shortTitle: "Clean Broadcast", iconName: "mic.badge.plus"),
    ]
}

private struct VoiceFXHeaderCard: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide
    @Binding var showingSavePresetSheet: Bool

    var body: some View {
        VoiceFXCard(
            title: "Character Voice Rack",
            iconName: "sparkles.tv",
            helpText: VoiceFXHelp.headerCard,
            hoverGuide: hoverGuide
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Toggle("Voice FX", isOn: enabledBinding)
                        .toggleStyle(.switch)
                        .font(.headline)
                        .help("Master bypass for Voice FX. When Off, your mic runs through pure zero-latency Parametric EQ.")
                    statusBadge
                    Divider().frame(height: 18)
                    presetMenu
                    Button("Save Preset…") { showingSavePresetSheet = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Save your current Voice FX rack settings as a reusable custom character preset.")
                    resetMenu
                    if let active = controller.activePreset, !active.isBuiltIn {
                        Button("Delete", role: .destructive) { controller.deleteCustomPreset(id: active.id) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Delete custom preset “\(active.name)”")
                    }
                    Spacer(minLength: 0)
                }

                Text(controller.activePreset?.tagline ?? "Manual rack configuration — hover any control for tips.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FeaturedArchetype.items) { chip in
                            VoiceFXArchetypeChip(
                                chip: chip,
                                isSelected: controller.activePresetID == chip.id,
                                onSelect: { controller.selectPreset(id: chip.id) }
                            )
                        }
                    }
                }
            }
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { controller.settings.isEnabled }, set: { controller.setEnabled($0) })
    }

    private var statusBadge: some View {
        let isOn = controller.settings.isEnabled
        let presetTitle = controller.activePreset?.name ?? "Custom Rack"
        return HStack(spacing: 5) {
            Circle().fill(isOn ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
            Text(isOn ? presetTitle : "Bypassed").font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background((isOn ? Color.accentColor : Color.secondary).opacity(0.14), in: Capsule())
    }

    private var presetMenu: some View {
        Menu {
            Section("Built-in Character Presets") {
                ForEach(VoiceFXPreset.builtInPresets) { presetMenuButton($0) }
            }
            if !controller.customPresets.isEmpty {
                Section("Custom Presets") {
                    ForEach(controller.customPresets) { presetMenuButton($0) }
                }
            }
            Divider()
            Button("Save Current as Preset…") { showingSavePresetSheet = true }
            if let active = controller.activePreset {
                Button("Revert to “\(active.name)”") { controller.resetActivePreset() }
                    .disabled(!controller.isModifiedFromActivePreset)
            }
            Button("Reset All FX to Neutral") { controller.resetToNeutral() }
            if let active = controller.activePreset, !active.isBuiltIn {
                Divider()
                Button("Delete Custom Preset", role: .destructive) { controller.deleteCustomPreset(id: active.id) }
            }
        } label: {
            let baseName = controller.activePreset?.name ?? "Custom / Unsaved"
            let displayName = controller.isModifiedFromActivePreset ? "\(baseName) •" : baseName
            Label(
                displayName,
                systemImage: controller.activePreset?.iconName ?? "slider.horizontal.3"
            )
            .frame(minWidth: 165, alignment: .leading)
        }
        .fixedSize()
        .help("Choose a built-in character preset or one of your saved custom presets.")
        .accessibilityLabel("Character preset picker")
    }

    private var resetMenu: some View {
        Menu {
            if let active = controller.activePreset {
                Button("Revert to “\(active.name)”") {
                    controller.resetActivePreset()
                }
                .disabled(!controller.isModifiedFromActivePreset)
            }
            Button("Reset All FX to Neutral") {
                controller.resetToNeutral()
            }
        } label: {
            Label("Reset", systemImage: "arrow.counterclockwise")
        }
        .controlSize(.small)
        .fixedSize()
        .help("Revert tweaks back to the active preset or reset every Voice FX module to neutral.")
        .accessibilityLabel("Reset Voice FX")
    }

    private func presetMenuButton(_ preset: VoiceFXPreset) -> some View {
        let title = controller.activePresetID == preset.id ? "✓ \(preset.name)" : preset.name
        return Button { controller.selectPreset(id: preset.id) } label: { Label(title, systemImage: preset.iconName) }
    }
}

private struct VoiceFXArchetypeChip: View {
    let chip: FeaturedArchetype
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            Label(chip.shortTitle, systemImage: chip.iconName)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? .accentColor : .secondary)
        .controlSize(.small)
    }
}

// MARK: - Self-Check Preview & Loopback Bar (#13)

private struct VoiceFXPreviewBar: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Self-Check Preview & Headphone Loopback",
            iconName: "headphones",
            helpText: VoiceFXHelp.previewCard,
            hoverGuide: hoverGuide
        ) {
            HStack(spacing: 12) {
                Button(isRecording ? "Stop & Play" : "Record 5s Voice Check") { controller.triggerVoiceCheck() }
                    .buttonStyle(.borderedProminent)
                    .tint(isRecording ? .red : .accentColor)
                    .controlSize(.small)
                    .help(
                        "Captures up to 5 seconds of your processed voice into temporary RAM only "
                        + "(never written to disk) and automatically plays it back."
                    )

                if canPlayOrStop {
                    Button(isPlaying ? "Stop" : "Play Back") { controller.togglePreviewPlayback() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Replay the in-memory voice check clip.")
                }

                previewStatusView
                Spacer(minLength: 8)

                Toggle("Hear Myself (Headphones)", isOn: liveMonitorBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Low-latency processed headphone monitor. Warns before enabling over open built-in speakers.")
            }
        }
    }

    private var isRecording: Bool {
        if case .recording = controller.previewStatus { return true }
        return false
    }

    private var isPlaying: Bool {
        if case .playing = controller.previewStatus { return true }
        return false
    }

    private var canPlayOrStop: Bool {
        switch controller.previewStatus {
        case .ready, .playing: true
        case .idle, .recording: false
        }
    }

    @ViewBuilder
    private var previewStatusView: some View {
        switch controller.previewStatus {
        case .idle:
            Text("In-memory only (never saved to disk) — record up to 5s to audition safely.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .recording(let progress):
            let clamped = min(max(progress, 0.0), 1.0)
            HStack(spacing: 8) {
                ProgressView(value: clamped).frame(width: 120)
                Text("Recording… \(Int((clamped * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .ready(let duration):
            Text(String(format: "Clip in RAM (%.1fs)", duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        case .playing(let progress):
            HStack(spacing: 8) {
                ProgressView(value: min(max(progress, 0.0), 1.0)).frame(width: 120)
                Text("Playing preview…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var liveMonitorBinding: Binding<Bool> {
        Binding(get: { controller.isLiveMonitorEnabled }, set: { controller.setLiveMonitorRequested($0) })
    }
}

// MARK: - Quick Macro Deck (#14)

private struct VoiceFXMacroDeck: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Quick Macro Deck",
            iconName: "dial.medium.fill",
            helpText: VoiceFXHelp.macroCard,
            hoverGuide: hoverGuide
        ) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Scale the active preset smoothly (100% = authored baseline). Hover or click (?) for guidance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Macros") { controller.resetMacros() }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(controller.macros == .neutral)
                        .help("Return all four macro sliders to the preset’s authored 100% baseline.")
                }
                HStack(spacing: 16) {
                    VStack(spacing: 5) {
                        macroSlider(\.depth, .macroDepth)
                        macroSlider(\.space, .macroSpace)
                    }
                    VStack(spacing: 5) {
                        macroSlider(\.grit, .macroGrit)
                        macroSlider(\.mix, .macroMix)
                    }
                }
            }
        }
    }

    private func macroSlider(_ keyPath: WritableKeyPath<VoiceFXMacros, Double>, _ spec: VoiceFXSliderSpec) -> some View {
        VoiceFXSliderRow(
            value: controller.macros[keyPath: keyPath],
            spec: spec,
            hoverGuide: hoverGuide,
            onChange: { newValue, persist in
                var next = controller.macros
                next[keyPath: keyPath] = newValue
                controller.updateMacros(next, persist: persist)
            }
        )
    }
}

// MARK: - Modular FX Rack Cards (#1–#12)

private struct VoiceFXPitchBadge: View {
    let controller: VoiceFXController

    var body: some View {
        let hz = controller.meters.detectedPitchHz
        VoiceFXMeterBadge(text: "Pitch: " + (hz > 0 ? "\(Int(hz.rounded())) Hz" : "—"))
    }
}

private struct VoiceFXGRBadge: View {
    let controller: VoiceFXController
    let keyPath: KeyPath<VoiceFXMeterSnapshot, Float>

    var body: some View {
        let grDB = max(0.0, Double(controller.meters[keyPath: keyPath]))
        VoiceFXMeterBadge(text: String(format: "GR -%.1f dB", grDB))
    }
}

private struct VoiceFXPitchCard: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Pitch, Formant & Sub-Octave",
            iconName: "waveform.path.ecg",
            helpText: VoiceFXHelp.pitchCard,
            hoverGuide: hoverGuide,
            collapsible: true,
            collapsedSummary: controller.pitchCardSummary
        ) {
            VoiceFXModuleSection(
                controller: controller,
                title: "Enable Pitch & Layering",
                keyPath: \.pitchEnabled,
                helpText: VoiceFXHelp.pitchSection,
                hoverGuide: hoverGuide,
                badge: VoiceFXPitchBadge(controller: controller)
            ) {
                VoiceFXSettingSlider(controller, \.pitchSemitones, .pitchSemitones, guide: hoverGuide)
                VoiceFXSettingSlider(controller, \.formantShiftSemitones, .formantShift, guide: hoverGuide)
                VoiceFXSettingSlider(controller, \.subOctaveMix, .subOctave, guide: hoverGuide)
                VoiceFXSettingSlider(controller, \.harmonySemitones, .harmonyShift, guide: hoverGuide)
                VoiceFXSettingSlider(controller, \.harmonyMix, .harmonyMix, guide: hoverGuide)
                VoiceFXSettingSlider(controller, \.pitchDryMix, .pitchDry, guide: hoverGuide)
            }
        }
    }
}

private struct VoiceFXDynamicsCard: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Cleanup & Vocal Dynamics",
            iconName: "gauge.with.dots.needle.67percent",
            helpText: VoiceFXHelp.dynamicsCard,
            hoverGuide: hoverGuide,
            collapsible: true,
            collapsedSummary: controller.dynamicsCardSummary
        ) {
            VStack(alignment: .leading, spacing: 7) {
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Pre-FX Noise Gate",
                    keyPath: \.gateEnabled,
                    helpText: VoiceFXHelp.gateSection,
                    hoverGuide: hoverGuide,
                    badge: VoiceFXGRBadge(controller: controller, keyPath: \.gateReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, \.gateThresholdDB, .gateThreshold, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.gateReleaseMs, .gateRelease, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Vocal Compressor",
                    keyPath: \.compressorEnabled,
                    helpText: VoiceFXHelp.compressorSection,
                    hoverGuide: hoverGuide,
                    badge: VoiceFXGRBadge(controller: controller, keyPath: \.compressorReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, \.compressorThresholdDB, .compThreshold, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.compressorRatio, .compRatio, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.compressorMakeupDB, .compMakeup, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Dynamic De-Esser",
                    keyPath: \.deEsserEnabled,
                    helpText: VoiceFXHelp.deEsserSection,
                    hoverGuide: hoverGuide,
                    badge: VoiceFXGRBadge(controller: controller, keyPath: \.deEsserReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, \.deEsserFrequencyHz, .deEsserFreq, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.deEsserThresholdDB, .deEsserThreshold, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.deEsserMaxReductionDB, .deEsserMaxCut, guide: hoverGuide)
                }
            }
        }
    }
}

private struct VoiceFXTextureCard: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Texture & Character FX",
            iconName: "bolt.horizontal.circle",
            helpText: VoiceFXHelp.textureCard,
            hoverGuide: hoverGuide,
            collapsible: true,
            collapsedSummary: controller.textureCardSummary
        ) {
            VStack(alignment: .leading, spacing: 7) {
                VoiceFXModuleSection(
                    controller: controller, title: "Growl / Overdrive", keyPath: \.driveEnabled,
                    helpText: VoiceFXHelp.driveSection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.driveAmount, .driveAmount, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.driveTone, .driveTone, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller, title: "8-Band Robot Vocoder", keyPath: \.robotizeEnabled,
                    helpText: VoiceFXHelp.vocoderSection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.robotFrequencyHz, .vocoderPitch, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.robotMix, .vocoderMix, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller, title: "Ring Modulator", keyPath: \.ringModEnabled,
                    helpText: VoiceFXHelp.ringModSection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.ringModFrequencyHz, .ringModFreq, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.ringModMix, .ringModMix, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller, title: "Bitcrusher", keyPath: \.crusherEnabled,
                    helpText: VoiceFXHelp.crusherSection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.bitDepth, .crusherBits, guide: hoverGuide)
                    downsampleSlider
                    VoiceFXSettingSlider(controller, \.crusherMix, .crusherMix, guide: hoverGuide)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller, title: "Chorus Micro-Doubler", keyPath: \.chorusEnabled,
                    helpText: VoiceFXHelp.chorusSection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.chorusRateHz, .chorusRate, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.chorusDepthMs, .chorusDepth, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.chorusMix, .chorusMix, guide: hoverGuide)
                }
            }
        }
    }

    private var downsampleSlider: some View {
        VoiceFXSliderRow(
            value: Double(controller.settings.downsampleFactor),
            spec: .crusherDownsample,
            hoverGuide: hoverGuide,
            onChange: { val, persist in
                controller.mutateSettings(persist: persist) { $0.downsampleFactor = Int(val.rounded()) }
            }
        )
    }
}

private struct VoiceFXSpaceCard: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide

    var body: some View {
        VoiceFXCard(
            title: "Space & Environment FX",
            iconName: "building.columns",
            helpText: VoiceFXHelp.spaceCard,
            hoverGuide: hoverGuide,
            collapsible: true,
            collapsedSummary: controller.spaceCardSummary
        ) {
            VStack(alignment: .leading, spacing: 7) {
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Reverb",
                    keyPath: \.reverbEnabled,
                    helpText: VoiceFXHelp.reverbSection,
                    hoverGuide: hoverGuide,
                    badge: reverbStylePicker
                ) {
                    VoiceFXSettingSlider(controller, \.reverbDecay, .reverbDecay, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.reverbDamping, .reverbDamping, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.reverbMix, .reverbMix, guide: hoverGuide)
                }

                Divider()

                VoiceFXModuleSection(
                    controller: controller, title: "Echo / Slapback Delay", keyPath: \.delayEnabled,
                    helpText: VoiceFXHelp.delaySection, hoverGuide: hoverGuide
                ) {
                    VoiceFXSettingSlider(controller, \.delayTimeMs, .delayTime, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.delayFeedback, .delayFeedback, guide: hoverGuide)
                    VoiceFXSettingSlider(controller, \.delayMix, .delayMix, guide: hoverGuide)
                }
            }
        }
    }

    private var reverbStylePicker: some View {
        Picker("Room", selection: reverbStyleBinding) {
            ForEach(VoiceReverbStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 136)
        .help("Choose the acoustic room character: Dark Cavern, Cathedral Hall, Metal Helmet, or Tight Booth.")
        .accessibilityLabel("Reverb room style")
    }

    private var reverbStyleBinding: Binding<VoiceReverbStyle> {
        Binding(
            get: { controller.settings.reverbStyle },
            set: { style in controller.selectReverbStyle(style) }
        )
    }
}

// MARK: - Hotkeys Footer Bar (#14)

private struct VoiceFXHotkeysFooter: View {
    let controller: VoiceFXController
    let hoverGuide: VoiceFXHoverGuide
    let shortcutLegend: [(keys: String, label: String)]

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Global Hotkeys", isOn: Binding(
                get: { controller.hotkeysEnabled },
                set: { controller.hotkeysEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            VoiceFXHelpButton(title: "Global Hotkeys", text: VoiceFXHelp.hotkeysFooter, hoverGuide: hoverGuide)

            Divider().frame(height: 16)

            if shortcutLegend.isEmpty {
                Text("Quick-toggle Voice FX and character slots from any app when enabled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(shortcutLegend.enumerated()), id: \.offset) { _, entry in
                            HStack(spacing: 5) {
                                Text(entry.keys)
                                    .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                Text(entry.label).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        .onHover { inside in
            if inside { hoverGuide.show(title: "Global Hotkeys", detail: VoiceFXHelp.hotkeysFooter) } else { hoverGuide.reset() }
        }
    }
}
