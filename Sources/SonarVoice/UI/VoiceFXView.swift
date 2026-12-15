import SwiftUI

/// Full Voice FX tab UI (#1–#14): character preset switcher, self-check loopback bar,
/// 4-slider macro deck, 2-column modular DSP rack, and global hotkeys footer.
public struct VoiceFXView: View {
    private let controller: VoiceFXController
    private let isEngineRunning: Bool
    private let onStartEngine: () -> Void
    private let shortcutLegend: [(keys: String, label: String)]

    @State private var showingSavePresetSheet = false

    private let rackColumns = [
        GridItem(.flexible(minimum: 330), spacing: 12, alignment: .top),
        GridItem(.flexible(minimum: 330), spacing: 12, alignment: .top),
    ]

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
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !isEngineRunning { engineStoppedBanner }
                VoiceFXHeaderCard(controller: controller, showingSavePresetSheet: $showingSavePresetSheet)
                VoiceFXPreviewBar(controller: controller)
                VoiceFXMacroDeck(controller: controller)
                LazyVGrid(columns: rackColumns, alignment: .leading, spacing: 12) {
                    VoiceFXPitchCard(controller: controller)
                    VoiceFXDynamicsCard(controller: controller)
                    VoiceFXTextureCard(controller: controller)
                    VoiceFXSpaceCard(controller: controller)
                }
                VoiceFXHotkeysFooter(controller: controller, shortcutLegend: shortcutLegend)
            }
            .padding(14)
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
    @Binding var showingSavePresetSheet: Bool

    var body: some View {
        VoiceFXCard(title: "Character Voice Rack", iconName: "sparkles.tv") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Toggle("Voice FX", isOn: enabledBinding).toggleStyle(.switch).font(.headline)
                    statusBadge
                    Divider().frame(height: 18)
                    presetMenu
                    Button("Save Preset…") { showingSavePresetSheet = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if let active = controller.activePreset, !active.isBuiltIn {
                        Button("Delete", role: .destructive) { controller.deleteCustomPreset(id: active.id) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Delete custom preset “\(active.name)”")
                    }
                    Spacer(minLength: 0)
                }

                Text(controller.activePreset?.tagline ?? "Manual rack configuration — save as a custom preset to recall anytime.")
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
            if let active = controller.activePreset, !active.isBuiltIn {
                Button("Delete Custom Preset", role: .destructive) { controller.deleteCustomPreset(id: active.id) }
            }
        } label: {
            Label(
                controller.activePreset?.name ?? "Custom / Unsaved",
                systemImage: controller.activePreset?.iconName ?? "slider.horizontal.3"
            )
            .frame(minWidth: 165, alignment: .leading)
        }
        .fixedSize()
        .accessibilityLabel("Character preset picker")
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

    var body: some View {
        VoiceFXCard(title: "Self-Check Preview & Headphone Loopback", iconName: "headphones") {
            HStack(spacing: 12) {
                Button(isRecording ? "Stop & Ready" : "Record 5s Voice Check") { controller.triggerVoiceCheck() }
                    .buttonStyle(.borderedProminent)
                    .tint(isRecording ? .red : .accentColor)
                    .controlSize(.small)

                if canPlayOrStop {
                    Button(isPlaying ? "Stop" : "Play Back") { controller.togglePreviewPlayback() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                previewStatusView
                Spacer(minLength: 8)

                Toggle("Hear Myself (Headphones)", isOn: liveMonitorBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Low-latency processed headphone monitor. Protected against open-speaker feedback.")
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
            Text("Record a short phrase to audition your Voice FX safely without live speakers.")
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
            Text(String(format: "Clip ready (%.1fs)", duration))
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
    private let columns = [GridItem(.flexible(minimum: 260), spacing: 16), GridItem(.flexible(minimum: 260), spacing: 16)]

    var body: some View {
        VoiceFXCard(title: "Quick Macro Deck", iconName: "dial.medium.fill") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Scale the active preset’s character smoothly (100% = authored baseline).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Macros") { controller.resetMacros() }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(controller.macros == .neutral)
                }
                LazyVGrid(columns: columns, spacing: 6) {
                    macroSlider("Depth & Octave", \.depth, format: VoiceFXFormat.macroScale)
                    macroSlider("Growl & Grit", \.grit, format: VoiceFXFormat.macroScale)
                    macroSlider("Cavern & Space", \.space, format: VoiceFXFormat.macroScale)
                    macroSlider("FX Wet/Dry Mix", \.mix, format: VoiceFXFormat.percent)
                }
            }
        }
    }

    private func macroSlider(
        _ label: String,
        _ keyPath: WritableKeyPath<VoiceFXMacros, Double>,
        format: @escaping (Double) -> String
    ) -> some View {
        VoiceFXSliderRow(
            label: label,
            value: controller.macros[keyPath: keyPath],
            range: 0.0...1.0,
            format: format,
            onChange: { newValue, persist in
                var next = controller.macros
                next[keyPath: keyPath] = newValue
                controller.updateMacros(next, persist: persist)
            }
        )
    }
}

// MARK: - Modular FX Rack Cards (#1–#12)

private struct VoiceFXPitchCard: View {
    let controller: VoiceFXController

    var body: some View {
        let hz = controller.meters.detectedPitchHz
        let pitchBadge = "Pitch: " + (hz > 0 ? "\(Int(hz.rounded())) Hz" : "—")
        VoiceFXCard(title: "Pitch, Formant & Sub-Octave", iconName: "waveform.path.ecg") {
            VoiceFXModuleSection(controller: controller, title: "Enable Pitch & Layering", keyPath: \.pitchEnabled, badgeText: pitchBadge) {
                VoiceFXSettingSlider(controller, "Pitch", \.pitchSemitones, -12.0...12.0, VoiceFXFormat.semitones)
                VoiceFXSettingSlider(controller, "Throat Formant", \.formantShiftSemitones, -12.0...12.0, VoiceFXFormat.semitones)
                VoiceFXSettingSlider(controller, "Sub-Octave -12 st", \.subOctaveMix, 0.0...1.0, VoiceFXFormat.percent)
                VoiceFXSettingSlider(controller, "Harmony Shift", \.harmonySemitones, -12.0...12.0, VoiceFXFormat.semitones)
                VoiceFXSettingSlider(controller, "Harmony Mix", \.harmonyMix, 0.0...1.0, VoiceFXFormat.percent)
                VoiceFXSettingSlider(controller, "Dry Voice Blend", \.pitchDryMix, 0.0...1.0, VoiceFXFormat.percent)
            }
        }
    }
}

private struct VoiceFXDynamicsCard: View {
    let controller: VoiceFXController

    var body: some View {
        VoiceFXCard(title: "Cleanup & Vocal Dynamics", iconName: "gauge.with.dots.needle.67percent") {
            VStack(alignment: .leading, spacing: 8) {
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Pre-FX Noise Gate",
                    keyPath: \.gateEnabled,
                    badgeText: grText(controller.meters.gateReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, "Threshold", \.gateThresholdDB, -70.0...(-15.0), VoiceFXFormat.decibelsInt)
                    VoiceFXSettingSlider(controller, "Release", \.gateReleaseMs, 20.0...500.0, VoiceFXFormat.millisecondsInt)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Vocal Compressor",
                    keyPath: \.compressorEnabled,
                    badgeText: grText(controller.meters.compressorReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, "Threshold", \.compressorThresholdDB, -40.0...0.0, VoiceFXFormat.decibelsInt)
                    VoiceFXSettingSlider(controller, "Ratio", \.compressorRatio, 1.5...12.0, VoiceFXFormat.ratio)
                    VoiceFXSettingSlider(controller, "Makeup", \.compressorMakeupDB, 0.0...18.0, VoiceFXFormat.positiveDB)
                }
                Divider()
                VoiceFXModuleSection(
                    controller: controller,
                    title: "Dynamic De-Esser",
                    keyPath: \.deEsserEnabled,
                    badgeText: grText(controller.meters.deEsserReductionDB)
                ) {
                    VoiceFXSettingSlider(controller, "Frequency", \.deEsserFrequencyHz, 4000.0...9000.0, VoiceFXFormat.hertzInt)
                    VoiceFXSettingSlider(controller, "Threshold", \.deEsserThresholdDB, -45.0...(-6.0), VoiceFXFormat.decibelsInt)
                    VoiceFXSettingSlider(controller, "Max Cut", \.deEsserMaxReductionDB, 0.0...15.0, VoiceFXFormat.decibelsTenths)
                }
            }
        }
    }

    private func grText(_ grDB: Float) -> String {
        String(format: "GR -%.1f dB", max(0.0, Double(grDB)))
    }
}

private struct VoiceFXTextureCard: View {
    let controller: VoiceFXController

    var body: some View {
        VoiceFXCard(title: "Texture & Character FX", iconName: "bolt.horizontal.circle") {
            VStack(alignment: .leading, spacing: 8) {
                VoiceFXModuleSection(controller: controller, title: "Growl / Overdrive", keyPath: \.driveEnabled) {
                    VoiceFXSettingSlider(controller, "Drive", \.driveAmount, 0.0...1.0, VoiceFXFormat.percent)
                    VoiceFXSettingSlider(controller, "Dark / Bright Tone", \.driveTone, -1.0...1.0, VoiceFXFormat.signedTone)
                }
                Divider()
                VoiceFXModuleSection(controller: controller, title: "8-Band Robot Vocoder", keyPath: \.robotizeEnabled) {
                    VoiceFXSettingSlider(controller, "Pitch", \.robotFrequencyHz, 55.0...330.0, VoiceFXFormat.hertzInt)
                    VoiceFXSettingSlider(controller, "Mix", \.robotMix, 0.0...1.0, VoiceFXFormat.percent)
                }
                Divider()
                VoiceFXModuleSection(controller: controller, title: "Ring Modulator", keyPath: \.ringModEnabled) {
                    VoiceFXSettingSlider(controller, "Carrier", \.ringModFrequencyHz, 20.0...800.0, VoiceFXFormat.hertzInt)
                    VoiceFXSettingSlider(controller, "Mix", \.ringModMix, 0.0...1.0, VoiceFXFormat.percent)
                }
                Divider()
                VoiceFXModuleSection(controller: controller, title: "Bitcrusher", keyPath: \.crusherEnabled) {
                    VoiceFXSettingSlider(controller, "Bit Depth", \.bitDepth, 4.0...16.0, VoiceFXFormat.bits)
                    downsampleSlider
                    VoiceFXSettingSlider(controller, "Mix", \.crusherMix, 0.0...1.0, VoiceFXFormat.percent)
                }
                Divider()
                VoiceFXModuleSection(controller: controller, title: "Chorus Micro-Doubler", keyPath: \.chorusEnabled) {
                    VoiceFXSettingSlider(controller, "Rate", \.chorusRateHz, 0.1...5.0, VoiceFXFormat.hertzDecimal)
                    VoiceFXSettingSlider(controller, "Depth", \.chorusDepthMs, 1.0...15.0, VoiceFXFormat.millisecondsTenths)
                    VoiceFXSettingSlider(controller, "Mix", \.chorusMix, 0.0...1.0, VoiceFXFormat.percent)
                }
            }
        }
    }

    private var downsampleSlider: some View {
        VoiceFXSliderRow(
            label: "Downsample",
            value: Double(controller.settings.downsampleFactor),
            range: 1.0...16.0,
            format: VoiceFXFormat.downsample,
            onChange: { val, persist in
                controller.mutateSettings(persist: persist) { $0.downsampleFactor = Int(val.rounded()) }
            }
        )
    }
}

private struct VoiceFXSpaceCard: View {
    let controller: VoiceFXController

    var body: some View {
        VoiceFXCard(title: "Space & Environment FX", iconName: "building.columns") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Reverb", isOn: Binding(
                        get: { controller.settings.reverbEnabled },
                        set: { val in controller.mutateSettings { $0.reverbEnabled = val } }
                    ))
                    .font(.subheadline.weight(.medium))
                    Spacer()
                    Picker("Room", selection: reverbStyleBinding) {
                        ForEach(VoiceReverbStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 145)
                    .accessibilityLabel("Reverb room style")
                }
                VStack(spacing: 5) {
                    VoiceFXSettingSlider(controller, "Decay", \.reverbDecay, 0.1...0.95, VoiceFXFormat.percent)
                    VoiceFXSettingSlider(controller, "Damping", \.reverbDamping, 0.0...1.0, VoiceFXFormat.percent)
                    VoiceFXSettingSlider(controller, "Mix", \.reverbMix, 0.0...0.75, VoiceFXFormat.percent)
                }
                .opacity(controller.settings.reverbEnabled ? 1.0 : 0.55)

                Divider()

                VoiceFXModuleSection(controller: controller, title: "Echo / Slapback Delay", keyPath: \.delayEnabled) {
                    VoiceFXSettingSlider(controller, "Time", \.delayTimeMs, 15.0...600.0, VoiceFXFormat.millisecondsInt)
                    VoiceFXSettingSlider(controller, "Feedback", \.delayFeedback, 0.0...0.75, VoiceFXFormat.percent)
                    VoiceFXSettingSlider(controller, "Mix", \.delayMix, 0.0...0.65, VoiceFXFormat.percent)
                }
            }
        }
    }

    private var reverbStyleBinding: Binding<VoiceReverbStyle> {
        Binding(
            get: { controller.settings.reverbStyle },
            set: { style in controller.mutateSettings { $0.reverbStyle = style } }
        )
    }
}

// MARK: - Hotkeys Footer Bar (#14)

private struct VoiceFXHotkeysFooter: View {
    let controller: VoiceFXController
    let shortcutLegend: [(keys: String, label: String)]

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Global Hotkeys", isOn: Binding(
                get: { controller.hotkeysEnabled },
                set: { controller.hotkeysEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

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
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

// MARK: - Save Preset Sheet & Leaf Primitives

private struct SaveVoiceFXPresetSheet: View {
    let controller: VoiceFXController
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var tagline: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Custom Voice FX Preset").font(.headline)
            TextField("Preset Name (e.g. Raid Boss, Space Marine)", text: $name).textFieldStyle(.roundedBorder)
            TextField("Optional tagline / description", text: $tagline).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    if controller.saveCustomPreset(name: name, tagline: tagline) != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}
