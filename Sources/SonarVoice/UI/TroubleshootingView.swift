import SwiftUI

struct TroubleshootingView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    private struct Item: Identifiable {
        let id = UUID()
        let symptom: String
        let advice: String
    }

    private let items: [Item] = [
        Item(symptom: "Engine stuck on “Starting…” or times out",
             advice: "macOS is usually blocking Microphone access. A stale permission after a rebuild "
                + "is the usual cause: open Privacy Settings → Microphone, toggle SonarVoice off/on, "
                + "or run `tccutil reset All com.sonarvoice.SonarVoice`, relaunch, and re-grant."),
        Item(symptom: "Engine runs but the virtual mic is silent",
             advice: "Install the SonarVoice Mic driver and wait for coreaudiod to reload. "
                + "If the toolbar says the writer is busy, another client holds the lease — quit it, "
                + "or wait; the app retries on its own. Check the Input ladder for signal, "
                + "and pick Channel 1 on 2-channel interfaces that put the mic on input 1."),
        Item(symptom: "Input CLIP lights",
             advice: "Lower gain on the audio interface or in System Settings ▸ Sound ▸ Input. "
                + "SonarVoice cannot undo analog clipping."),
        Item(symptom: "EQ doesn't seem to change the sound",
             advice: "Check Bypass is off, the active profile has bands, and Zoom/Meet/Discord is "
                + "set to SonarVoice Mic (after the driver lands). The Post spectrum trace should follow your curve."),
        Item(symptom: "Audio glitch when switching devices",
             advice: "A brief gap during a device switch is expected — the capture path is rebuilt "
                + "for the new device (with a fade, not a click). If audio doesn't come back, use Reset Audio Engine."),
        Item(symptom: "Sound is fine but CPU seems high",
             advice: "Spectrum analysis only runs while the graph is on screen. Close the main "
                + "window (the menu bar item keeps working) and analysis pauses automatically."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Troubleshooting")
                    .font(.headline)
                Spacer()
                Button("Open Privacy Settings") { appModel.openPrivacySettings() }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Label(item.symptom, systemImage: "questionmark.circle")
                                .font(.callout.bold())
                            Text(item.advice)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Text("Still stuck? Open an issue with your macOS version, input device, and Console logs filtered by “com.sonarvoice”.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }
}
