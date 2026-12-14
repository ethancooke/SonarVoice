import SwiftUI

struct AboutView: View {
    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "mic.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)

            VStack(spacing: 2) {
                Text("SonarVoice")
                    .font(.title.bold())
                Text(version)
                    .foregroundStyle(.secondary)
                Text("Mic-side parametric EQ for macOS")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                attribution("SonarForge",
                            "DSP, realtime engine discipline, and the EQ editor were adapted from SonarForge "
                                + "(Apache 2.0), flipped from the output path to the microphone input path.",
                            link: "https://github.com/ethancooke/SonarForge")
                attribution("Apple",
                            "Built on Core Audio HAL IOProcs, Accelerate/vDSP, and Apple's audio sample code.",
                            link: nil)
            }
            .font(.caption)

            Divider()

            Text("Apache License 2.0. All audio processing is strictly local. Self-monitoring through speakers is out of scope.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 28)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func attribution(_ title: String, _ text: String, link: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title).bold()
                if let link, let url = URL(string: link) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .accessibilityLabel("Open \(title) website")
                }
            }
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
