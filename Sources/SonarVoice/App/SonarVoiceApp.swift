import SwiftUI

@main
struct SonarVoiceApp: App {
    @State private var appModel = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("SonarVoice", id: "main") {
            ContentView()
                .environment(appModel)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 980, height: 620)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Profiles") {
                Toggle("Bypass", isOn: Binding(
                    get: { appModel.isBypassed },
                    set: { _ in appModel.toggleBypass() }
                ))
                .keyboardShortcut("b", modifiers: .command)

                Divider()

                ForEach(Array(appModel.profileManager.quickSwitchProfiles.prefix(9).enumerated()), id: \.element.id) { index, profile in
                    Button {
                        appModel.selectProfile(id: profile.id)
                    } label: {
                        Text(profile.isFavorite ? "★ \(profile.name)" : profile.name)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }

            CommandMenu("Voice FX") {
                Toggle("Enable Voice FX", isOn: Binding(
                    get: { appModel.voiceFX.settings.isEnabled },
                    set: { appModel.voiceFX.setEnabled($0) }
                ))
                .keyboardShortcut("v", modifiers: [.command, .option])

                Button("Open Parametric EQ Tab") {
                    appModel.selectedTab = .parametricEQ
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])

                Button("Open Voice FX Tab") {
                    appModel.selectedTab = .voiceFX
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])

                Divider()

                Button("Record 5s Voice Check") {
                    appModel.selectedTab = .voiceFX
                    appModel.voiceFX.triggerVoiceCheck()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])

                Divider()

                ForEach(appModel.voiceFX.allPresets) { preset in
                    Button(preset.name) {
                        appModel.voiceFX.selectPreset(id: preset.id)
                    }
                }
            }

            CommandGroup(replacing: .help) {
                Button("SonarVoice Help…") {
                    appModel.showingWelcome = true
                }
                .keyboardShortcut("?", modifiers: .command)

                Button("Welcome to SonarVoice…") {
                    appModel.showingWelcome = true
                }
                Button("Keyboard Shortcuts…") {
                    appModel.showingShortcutsHelp = true
                }
                .keyboardShortcut("/", modifiers: [.command, .shift])
                Button("Troubleshooting…") {
                    appModel.showingTroubleshooting = true
                }
            }

            CommandGroup(replacing: .appInfo) {
                Button("About SonarVoice") {
                    openWindow(id: "about")
                }
            }
        }

        Window("About SonarVoice", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContent()
                .environment(appModel)
        } label: {
            Image(systemName: appModel.isBypassed ? "mic.slash"
                  : appModel.isProcessing ? "mic.fill"
                  : "mic")
        }
        .menuBarExtraStyle(.window)
    }
}
