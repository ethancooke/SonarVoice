import SwiftUI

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
