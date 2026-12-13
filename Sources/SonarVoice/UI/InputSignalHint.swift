import SwiftUI

struct InputSignalHint: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch appModel.inputSignalStatus {
        case .neverReceived:
            VStack(alignment: .leading, spacing: 6) {
                Text("No audio has come in since the engine started. If the mic is muted or "
                    + "gain is at zero, turn it up. If you expect signal, macOS may be blocking "
                    + "Microphone access — a denied permission delivers silence, not an error.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Privacy Settings") { appModel.openPrivacySettings() }
                    Button("Troubleshooting…") { appModel.showingTroubleshooting = true }
                }
                .controlSize(.small)
            }
        case .stalled:
            VStack(alignment: .leading, spacing: 6) {
                Text("The engine stopped processing audio. Reset the audio engine to rebuild the capture path.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Reset Audio Engine") { appModel.resetAudioEngine() }
                    Button("Troubleshooting…") { appModel.showingTroubleshooting = true }
                }
                .controlSize(.small)
            }
        case .unknown, .receiving, .quiet:
            EmptyView()
        }
    }
}

extension InputSignalStatus {
    var isRunningWarning: Bool {
        self == .neverReceived || self == .stalled
    }
}
