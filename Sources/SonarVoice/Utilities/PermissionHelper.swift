import AppKit
import Foundation

/// Helpers for directing the user to the Microphone privacy pane.
///
/// Capture uses a HAL IOProc on the selected physical input device, which
/// requires Microphone access (`NSMicrophoneUsageDescription`).
enum PermissionHelper {
    static func openMicrophonePrivacySettings() {
        let pref = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        if let url = URL(string: pref) {
            NSWorkspace.shared.open(url)
        }
    }
}
