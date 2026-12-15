import SwiftUI
import SonarVoiceShared

struct MenuBarContent: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = appModel

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("SonarVoice")
                    .font(.headline)
                Spacer()
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            .padding(.bottom, 4)

            Divider()

            Toggle("Engine Running", isOn: Binding(
                get: { appModel.isProcessing },
                set: { _ in appModel.toggleEngine() }
            ))

            Toggle("Bypass", isOn: Binding(
                get: { appModel.isBypassed },
                set: { _ in appModel.toggleBypass() }
            ))

            Toggle("Safety limiter", isOn: $model.limiterEnabled)

            Toggle("Voice FX", isOn: Binding(
                get: { appModel.voiceFX.settings.isEnabled },
                set: { appModel.voiceFX.setEnabled($0) }
            ))

            Menu {
                ForEach(appModel.voiceFX.allPresets) { preset in
                    Button {
                        appModel.voiceFX.selectPreset(id: preset.id)
                    } label: {
                        if appModel.voiceFX.activePresetID == preset.id && appModel.voiceFX.settings.isEnabled {
                            Label(preset.name, systemImage: "checkmark")
                        } else {
                            Label(preset.name, systemImage: preset.iconName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Character:")
                        .foregroundStyle(.secondary)
                    Text(appModel.voiceFX.activePreset?.name ?? "Custom")
                        .lineLimit(1)
                }
                .font(.caption)
            }
            .controlSize(.small)

            Picker("Virtual mic", selection: $model.virtualMicChannelMode) {
                ForEach(VirtualMicChannelMode.allModes, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            .help(
                "Channel layout advertised by SonarVoice Mic. "
                + "Stereo (L=R) duplicates mono to both channels; Mono exposes a 1-channel mic.")

            MenuBarMiniMeter()
                .padding(.vertical, 2)

            HStack(spacing: 8) {
                Button("Open Main Window") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }

            Divider()

            Text("Profiles")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Array(appModel.profileManager.quickSwitchProfiles.prefix(9).enumerated()), id: \.element.id) { index, profile in
                Button {
                    appModel.selectProfile(id: profile.id)
                } label: {
                    HStack {
                        if profile.isFavorite {
                            Image(systemName: "star.fill")
                                .foregroundStyle(.yellow)
                                .imageScale(.small)
                        }
                        Text(profile.name)
                        Spacer()
                        if profile.id == appModel.profileManager.activeProfileID {
                            Image(systemName: "checkmark")
                        } else {
                            Text("⌘\(index + 1)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }

            Divider()

            Button("Quit SonarVoice") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(8)
        .frame(width: 240)
    }

    private var statusText: String {
        switch appModel.engineState {
        case .running:
            switch appModel.inputSignalStatus {
            case .neverReceived: "No Input"
            case .stalled:       "Not Processing"
            default:             appModel.isBypassed ? "Bypassed" : "Active"
            }
        case .idle:     "Off"
        case .starting: "Starting…"
        case .failed:   "Error"
        }
    }

    private var statusColor: Color {
        switch appModel.engineState {
        case .running:
            appModel.inputSignalStatus.isRunningWarning ? .yellow : (appModel.isBypassed ? .orange : .green)
        case .idle:     .secondary
        case .starting: .yellow
        case .failed:   .red
        }
    }
}

struct MenuBarMiniMeter: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            channel(
                title: "In",
                peak: appModel.inputPeakDBFS,
                hold: appModel.inputPeakHoldDBFS,
                clip: appModel.inputClipActive,
                clear: appModel.clearInputClipIndicator)
            channel(
                title: "Out",
                peak: appModel.outputPeakDBFS,
                hold: appModel.outputPeakHoldDBFS,
                clip: appModel.outputClipActive,
                clear: appModel.clearOutputClipIndicator)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu bar level meter")
        .onAppear { appModel.menuBarMeterVisible = true }
        .onDisappear { appModel.menuBarMeterVisible = false }
    }

    private func channel(
        title: String,
        peak: Float,
        hold: Float,
        clip: Bool,
        clear: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 2) {
            LadderMeter(peakDBFS: peak, holdDBFS: hold, clipLatched: clip)
                .frame(width: 16, height: 70)
                .accessibilityLabel(title == "In" ? "Input level" : "Output level")
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button(clip ? "CLIP" : "—") {
                clear()
            }
            .buttonStyle(.plain)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(clip ? Color.red : Color.secondary)
            .help(title == "In"
                ? "Input clip: lower interface or macOS input gain. Analog clipping cannot be undone."
                : "Output clip (post-EQ, pre-sink). Enable the safety limiter or lower preamp.")
        }
    }
}
