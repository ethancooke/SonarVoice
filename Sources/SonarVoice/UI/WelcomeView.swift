import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Welcome to SonarVoice")
                        .font(.title2.bold())
                    Text("Mic-side parametric EQ for macOS")
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Image(systemName: "1.circle.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("How it works").bold()
                        Text("SonarVoice captures a physical microphone, applies your parametric EQ, "
                            + "and delivers the result to a virtual input named SonarVoice Mic that Zoom, "
                            + "Meet, Discord, and OBS can select. It never touches system output.")
                    }
                }
                GridRow {
                    Image(systemName: "2.circle.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("One permission").bold()
                        Text("""
                        The first time you start the engine, macOS asks for **Microphone** \
                        access. If you deny it, SonarVoice can't hear anything to equalize. \
                        You can change it later in System Settings ▸ Privacy & Security ▸ Microphone.
                        """)
                    }
                }
                GridRow {
                    Image(systemName: "3.circle.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pick a mic-correction preset").bold()
                        Text("""
                        Start from Flat, Dynamic/Broadcast Mic, Condenser De-Harsh, \
                        Built-in Laptop Mic Cleanup, Headset/Bluetooth Clarity, or \
                        Rumble & Plosive Cut — then drag the curve.
                        """)
                    }
                }
            }
            .font(.callout)

            Label(
                "EQ boosts can clip the processed signal. Use Auto Preamp, lower interface gain "
                    + "if the input ladder hits red, and leave the safety limiter on.",
                systemImage: "exclamationmark.triangle"
            )
                .font(.caption)
                .foregroundStyle(.secondary)

            if let message = appModel.driverInstallState.bannerMessage,
               appModel.hasBundledDriverInstaller {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(appModel.driverInstallState.actionTitle) {
                        appModel.launchDriverInstaller()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(10)
                .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if let installError = appModel.driverInstallError {
                Text(installError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button("Open Privacy Settings") {
                    appModel.openPrivacySettings()
                }
                Spacer()
                Button("Not Now") { dismiss() }
                Button(appModel.isProcessing ? "Continue" : "Start the Engine") {
                    if appModel.isProcessing {
                        dismiss()
                    } else {
                        appModel.startEngine()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onChange(of: appModel.isProcessing) { _, isRunning in
            if isRunning { dismiss() }
        }
        .onDisappear {
            appModel.markWelcomeSeen()
        }
    }
}
