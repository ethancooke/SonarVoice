import AppKit
import SwiftUI

/// Unified top-of-window signal-flow bar showing the live audio pipeline:
/// `Physical Mic → Voice FX → Parametric EQ → SonarVoice Mic`.
///
/// Serves as both a live status strip and the workspace switcher so users can
/// inspect, toggle, or change presets on either stage from either tab without
/// crowding smaller screens.
struct SignalChainStrip: View {
    @Environment(AppModel.self) private var appModel
    @State private var showingRoutingGuide = false
    @State private var hoveredStage: MainWorkspaceTab?

    var body: some View {
        HStack(spacing: 6) {
            inputBadge
            chainArrow
            voiceFXNode
            chainArrow
            parametricEQNode
            chainArrow
            outputBadge
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.60),
            in: RoundedRectangle(cornerRadius: 9)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var chainArrow: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    // MARK: - Input Node

    private var inputBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: "mic.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(appModel.isProcessing ? Color.green : Color.secondary)
            Text(activeInputName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 128, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        .help("Physical microphone feeding SonarVoice: \(activeInputName)")
    }

    private var activeInputName: String {
        if let uid = appModel.selectedInputUID,
           let match = appModel.inputDevices.first(where: { $0.uid == uid }) {
            return match.name
        }
        return "System Mic"
    }

    // MARK: - Stage 1: Voice FX Node

    private var voiceFXNode: some View {
        let fx = appModel.voiceFX
        let isSelected = appModel.selectedTab == .voiceFX
        let isOn = fx.settings.isEnabled && !appModel.isBypassed
        let presetTitle: String = {
            if !fx.settings.isEnabled { return "Off" }
            let base = fx.activePreset?.name ?? "Custom"
            return fx.isModifiedFromActivePreset ? "\(base) •" : base
        }()

        return HStack(spacing: 0) {
            Button {
                fx.setEnabled(!fx.settings.isEnabled)
            } label: {
                Circle()
                    .fill(isOn ? Color.green : Color.secondary.opacity(0.40))
                    .frame(width: 8, height: 8)
                    .padding(.leading, 9)
                    .padding(.trailing, 6)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(fx.settings.isEnabled ? "Turn Voice FX off" : "Turn Voice FX on")
            .accessibilityLabel(fx.settings.isEnabled ? "Disable Voice FX" : "Enable Voice FX")

            Button {
                appModel.selectedTab = .voiceFX
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Text("Voice FX")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(presetTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(fx.settings.isEnabled ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 135, alignment: .leading)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredStage = hovering ? .voiceFX : (hoveredStage == .voiceFX ? nil : hoveredStage)
            }
            .help("Click to open the Voice FX workspace (Stage 1 — runs before Parametric EQ)")

            Menu {
                Toggle("Voice FX Enabled", isOn: Binding(
                    get: { fx.settings.isEnabled },
                    set: { fx.setEnabled($0) }
                ))
                Divider()
                Section("Built-in Presets") {
                    ForEach(VoiceFXPreset.builtInPresets) { preset in
                        Button {
                            fx.selectPreset(id: preset.id)
                        } label: {
                            let title = fx.activePresetID == preset.id ? "✓ \(preset.name)" : preset.name
                            Label(title, systemImage: preset.iconName)
                        }
                    }
                }
                if !fx.customPresets.isEmpty {
                    Section("Custom Presets") {
                        ForEach(fx.customPresets) { preset in
                            Button {
                                fx.selectPreset(id: preset.id)
                            } label: {
                                let title = fx.activePresetID == preset.id ? "✓ \(preset.name)" : preset.name
                                Label(title, systemImage: preset.iconName)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Quick-switch Voice FX preset from any tab")
            .accessibilityLabel("Quick-switch Voice FX preset")
        }
        .background(
            stageFill(isSelected: isSelected, isHovered: hoveredStage == .voiceFX, isActive: isOn),
            in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    stageBorder(isSelected: isSelected, isHovered: hoveredStage == .voiceFX),
                    lineWidth: isSelected ? 1.25 : 0.75
                )
        )
    }

    // MARK: - Stage 2: Parametric EQ Node

    private var parametricEQNode: some View {
        let isSelected = appModel.selectedTab == .parametricEQ
        let isActive = !appModel.isBypassed
        let subtitle = appModel.isBypassed ? "Bypassed" : appModel.currentProfile.name

        return HStack(spacing: 0) {
            Button {
                appModel.toggleBypass()
            } label: {
                Circle()
                    .fill(isActive ? Color.green : Color.orange.opacity(0.75))
                    .frame(width: 8, height: 8)
                    .padding(.leading, 9)
                    .padding(.trailing, 6)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(appModel.isBypassed ? "Resume EQ & FX processing (⌘B)" : "Bypass all EQ & FX processing (⌘B)")
            .accessibilityLabel(appModel.isBypassed ? "Disable master bypass" : "Enable master bypass")

            Button {
                appModel.selectedTab = .parametricEQ
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Text("Parametric EQ")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isActive ? Color.primary : Color.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 145, alignment: .leading)
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredStage = hovering ? .parametricEQ : (hoveredStage == .parametricEQ ? nil : hoveredStage)
            }
            .help("Click to open the Parametric EQ workspace (Stage 2 — shapes tone after Voice FX)")

            Menu {
                Toggle("Master Bypass (⌘B)", isOn: Binding(
                    get: { appModel.isBypassed },
                    set: { appModel.setBypass($0) }
                ))
                Divider()
                ForEach(appModel.profileManager.profiles) { profile in
                    Button {
                        appModel.selectProfile(id: profile.id)
                    } label: {
                        if profile.id == appModel.profileManager.activeProfileID {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Quick-switch Parametric EQ profile from any tab")
            .accessibilityLabel("Quick-switch Parametric EQ profile")
        }
        .background(
            stageFill(isSelected: isSelected, isHovered: hoveredStage == .parametricEQ, isActive: isActive),
            in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    stageBorder(isSelected: isSelected, isHovered: hoveredStage == .parametricEQ),
                    lineWidth: isSelected ? 1.25 : 0.75
                )
        )
    }

    // MARK: - Output Node + Educational Routing Popover

    private var outputBadge: some View {
        let dotColor: Color = {
            guard appModel.isProcessing else { return Color.secondary.opacity(0.45) }
            return appModel.virtualMicStatus.isConnected ? Color.green : Color.orange
        }()

        return Button {
            showingRoutingGuide.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Image(systemName: "megaphone.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(appModel.virtualMicStatus.isConnected ? Color.accentColor : Color.secondary)
                Text("SonarVoice Mic")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help("Click for setup tips on routing SonarVoice Mic into Discord, Zoom, Telegram, and other apps.")
        .popover(isPresented: $showingRoutingGuide, arrowEdge: .bottom) {
            VirtualMicRoutingPopover()
        }
    }

    // MARK: - Visual Styling

    private func stageFill(isSelected: Bool, isHovered: Bool, isActive: Bool) -> Color {
        if isSelected {
            return Color.accentColor.opacity(0.16)
        }
        if isHovered {
            return Color.primary.opacity(0.11)
        }
        return isActive ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03)
    }

    private func stageBorder(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return Color.accentColor.opacity(0.75)
        }
        return isHovered ? Color.primary.opacity(0.24) : Color.primary.opacity(0.10)
    }
}

private struct VirtualMicRoutingPopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Using SonarVoice Mic in Other Apps", systemImage: "megaphone.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 7) {
                routingStep(
                    number: "1",
                    title: "Apps with a mic picker (Zoom, Discord, OBS, Meet)",
                    detail: "Open that app’s Audio/Voice settings and select “SonarVoice Mic” as your microphone."
                )
                routingStep(
                    number: "2",
                    title: "Apps that follow macOS Default Input (Telegram, FaceTime, Voice Memos)",
                    detail: "Some apps ignore their in-app mic dropdown and always capture macOS’s default input. "
                        + "In System Settings → Sound → Input, select “SonarVoice Mic” while keeping your physical "
                        + "microphone selected inside SonarVoice."
                )
                routingStep(
                    number: "3",
                    title: "Tip for Voice FX in calls",
                    detail: "Turn off aggressive Noise Suppression in your call app if it fights deep pitch or cavern effects."
                )
            }

            Divider()

            HStack {
                Text("SonarVoice never changes your Mac’s default mic automatically.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Open Sound Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
    }

    private func routingStep(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(Color.accentColor, in: Circle())
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
