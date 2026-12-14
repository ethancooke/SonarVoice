import SwiftUI
import SonarVoiceShared

/// Compact engine lifecycle cluster for the window toolbar:
/// status dot, input device picker, channel selector, Start/Stop, Reset.
struct EngineToolbarControls: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 8, height: 8)
                Text(statusLabel)
                    .font(.callout)
                    .lineLimit(1)
                    .fixedSize()
            }
            .help(statusTooltip)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Audio engine status: \(statusLabel)")

            Divider()
                .frame(height: 14)

            Menu {
                Button {
                    appModel.selectedInputUID = nil
                } label: {
                    if appModel.selectedInputUID == nil {
                        Label("System Default", systemImage: "checkmark")
                    } else {
                        Text("System Default")
                    }
                }
                ForEach(appModel.inputDevices) { device in
                    Button {
                        appModel.selectedInputUID = device.uid
                    } label: {
                        if appModel.selectedInputUID == device.uid {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Text(device.name)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "mic")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(selectedInputName)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 165, alignment: .leading)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Input device: \(selectedInputName)")
            .help("Physical microphone SonarVoice captures")

            Menu {
                Section("Input Channel") {
                    ForEach(InputChannelMode.allCases, id: \.self) { mode in
                        Button {
                            appModel.inputChannelMode = mode
                        } label: {
                            if appModel.inputChannelMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                }
                Section("Virtual Mic Output") {
                    ForEach(VirtualMicChannelMode.allModes, id: \.self) { mode in
                        Button {
                            appModel.virtualMicChannelMode = mode
                        } label: {
                            if appModel.virtualMicChannelMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                }
            } label: {
                Text(appModel.inputChannelMode.displayName)
                    .font(.callout)
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(
                "Input channel: \(appModel.inputChannelMode.displayName), "
                + "virtual mic output: \(appModel.virtualMicChannelMode.displayName)")
            .help("Input channel feeding the mono EQ, and virtual mic output layout (Stereo L=R or Mono).")

            Divider()
                .frame(height: 14)

            HStack(spacing: 8) {
                Button {
                    appModel.toggleEngine()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: startStopSymbol)
                            .font(.system(size: 10, weight: .semibold))
                        Text(startStopTitle)
                            .font(.callout.weight(.medium))
                    }
                }
                .buttonStyle(.borderless)
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .fixedSize()
                .disabled(isStarting)
                .help(appModel.isProcessing
                      ? "Stop the audio engine (⇧⌘E)"
                      : "Start the audio engine (⇧⌘E)")

                Button {
                    appModel.resetAudioEngine()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
                .disabled(!appModel.isProcessing)
                .accessibilityLabel("Reset audio engine")
                .help(appModel.isProcessing
                      ? "Reset the audio engine — full teardown and rebuild of the capture path."
                      : "Start the engine first to reset the audio capture path.")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
    }

    private var selectedInputName: String {
        guard let uid = appModel.selectedInputUID,
              let match = appModel.inputDevices.first(where: { $0.uid == uid }) else {
            return "System Default"
        }
        return match.name
    }

    private var isStarting: Bool {
        if case .starting = appModel.engineState { return true }
        return false
    }

    private var startStopTitle: String {
        if appModel.isProcessing { return "Stop" }
        if isStarting { return "Starting…" }
        return "Start"
    }

    private var startStopSymbol: String {
        appModel.isProcessing ? "stop.fill" : "play.fill"
    }

    private var statusLabel: String {
        switch appModel.engineState {
        case .idle:     "Idle"
        case .starting: "Starting…"
        case .failed:   "Failed"
        case .running:
            if !appModel.virtualMicStatus.isConnected {
                "Running · no virtual mic"
            } else {
                switch appModel.inputSignalStatus {
                case .unknown, .receiving: "Running"
                case .quiet:               "Running · quiet"
                case .neverReceived:       "No audio"
                case .stalled:             "Not processing"
                }
            }
        }
    }

    private var statusTooltip: String {
        switch appModel.engineState {
        case .idle:
            "Audio engine is stopped."
        case .starting:
            "Audio engine is starting…"
        case .failed(let reason):
            reason
        case .running:
            if let micIssue = appModel.virtualMicStatus.userFacingIssue {
                micIssue
            } else {
                switch appModel.inputSignalStatus {
                case .unknown, .receiving:
                    "Capturing the selected microphone and sending EQ'd audio to SonarVoice Mic."
                case .quiet:
                    "Engine is running; the microphone is currently silent."
                case .neverReceived:
                    "Engine started, but no audio has arrived yet (muted mic, or Microphone permission denied)."
                case .stalled:
                    "Engine stopped processing audio. Reset the audio engine to recover."
                }
            }
        }
    }

    private var stateColor: Color {
        switch appModel.engineState {
        case .idle:     .gray
        case .starting: .yellow
        case .running:
            if !appModel.virtualMicStatus.isConnected || appModel.inputSignalStatus.isRunningWarning {
                .yellow
            } else {
                .green
            }
        case .failed:   .red
        }
    }
}

struct EngineStatusBanner: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        VStack(spacing: 8) {
            if let message = appModel.driverInstallState.bannerMessage {
                banner(tint: .orange) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if appModel.hasBundledDriverInstaller {
                            Button(appModel.driverInstallState.actionTitle) {
                                appModel.launchDriverInstaller()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }
            }
            if let installError = appModel.driverInstallError {
                banner(tint: .red) {
                    HStack(spacing: 10) {
                        Text(installError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Dismiss") { appModel.clearDriverInstallError() }
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
            engineStateBanner
        }
    }

    @ViewBuilder
    private var engineStateBanner: some View {
        switch appModel.engineState {
        case .starting:
            banner(tint: .yellow) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Starting… If this hangs, macOS is often waiting on or blocking "
                        + "Microphone permission (especially after a rebuild). "
                        + "A timeout is reported after about 10 seconds.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings") {
                        appModel.openPrivacySettings()
                    }
                    .controlSize(.small)
                }
            }
        case .failed(let reason):
            banner(tint: .red) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if looksLikePermissionFailure(reason) {
                        Text("Tip: after a Debug rebuild the system sometimes keeps a stale "
                            + "permission entry. Open Privacy Settings, toggle SonarVoice off/on, "
                            + "or run: tccutil reset All com.sonarvoice.SonarVoice — then relaunch.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Button("Open Privacy Settings") {
                            appModel.openPrivacySettings()
                        }
                        Button("Retry") {
                            appModel.startEngine()
                        }
                        Button("Troubleshooting…") {
                            appModel.showingTroubleshooting = true
                        }
                    }
                    .controlSize(.small)
                }
            }
        case .running:
            Group {
                if let micIssue = appModel.virtualMicStatus.userFacingIssue {
                    banner(tint: .orange) {
                        HStack(spacing: 10) {
                            Text(micIssue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if canOfferDriverReinstall(for: appModel.virtualMicStatus) {
                                Spacer(minLength: 8)
                                Button(appModel.driverInstallState.actionTitle) {
                                    appModel.launchDriverInstaller()
                                }
                                .controlSize(.small)
                                .fixedSize()
                            }
                        }
                    }
                }
                if appModel.inputSignalStatus.isRunningWarning {
                    banner(tint: .orange) {
                        InputSignalHint()
                    }
                }
            }
        case .idle:
            banner(tint: .secondary) {
                HStack(spacing: 10) {
                    Image(systemName: "mic")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Engine stopped — pick a microphone and start the engine to EQ it into SonarVoice Mic.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Start Engine") {
                        appModel.startEngine()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
    }

    private func banner<Content: View>(tint: Color, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(tint.opacity(0.22), lineWidth: 1)
            )
    }

    private func canOfferDriverReinstall(for status: VirtualMicSinkStatus) -> Bool {
        guard appModel.hasBundledDriverInstaller,
              !appModel.driverInstallState.needsInstallOrUpdate,
              case .unavailable(let reason) = status else {
            return false
        }
        return !reason.contains("only supports 44.1 / 48 kHz")
    }

    private func looksLikePermissionFailure(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        return lower.contains("permission")
            || lower.contains("timed out")
            || lower.contains("tccutil")
            || lower.contains("microphone")
    }
}
