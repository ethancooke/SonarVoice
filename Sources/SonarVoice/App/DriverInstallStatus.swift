import AppKit
import Foundation

/// Installation state of `/Library/Audio/Plug-Ins/HAL/SonarVoice.driver`
/// relative to the running SonarVoice app version.
enum DriverInstallState: Equatable, Sendable {
    case notInstalled
    case outdated(installed: String, required: String)
    case ready(version: String)

    var needsInstallOrUpdate: Bool {
        switch self {
        case .notInstalled, .outdated: true
        case .ready: false
        }
    }

    var actionTitle: String {
        switch self {
        case .notInstalled: "Install Driver…"
        case .outdated:     "Update Driver…"
        case .ready:        "Reinstall Driver…"
        }
    }

    var bannerMessage: String? {
        switch self {
        case .notInstalled:
            "SonarVoice Mic driver isn’t installed yet. Install it so Zoom, Discord, Meet, and OBS can hear your EQ’d microphone."
        case .outdated(let installed, let required):
            "SonarVoice Mic driver update available (v\(installed) → v\(required)). Update to keep virtual mic audio working smoothly."
        case .ready:
            nil
        }
    }
}

/// Checks whether the system HAL virtual-mic driver is installed and up to date,
/// and locates/opens the self-contained driver installer bundled inside the app.
enum DriverInstallChecker {
    static let defaultDriverBundleURL = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/SonarVoice.driver")
    static let bundledInstallerName = "SonarVoice-Driver"
    static let bundledInstallerExtension = "pkg"

    static func inspect(
        driverBundleURL: URL = defaultDriverBundleURL,
        appBundle: Bundle = .main,
        appVersion: String? = nil,
        appBuild: String? = nil
    ) -> DriverInstallState {
        let plistURL = driverBundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return .notInstalled
        }

        let installedVersion = (plist["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let installedBuild = (plist["CFBundleVersion"] as? String) ?? "0"

        let requiredVersion = appVersion
            ?? (appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? "0.1.0"
        let requiredBuild = appBuild
            ?? (appBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            ?? "1"

        switch compareVersions(installedVersion, requiredVersion) {
        case .orderedAscending:
            return .outdated(installed: installedVersion, required: requiredVersion)
        case .orderedDescending:
            return .ready(version: installedVersion)
        case .orderedSame:
            if compareVersions(installedBuild, requiredBuild) == .orderedAscending {
                return .outdated(
                    installed: "\(installedVersion) (\(installedBuild))",
                    required: "\(requiredVersion) (\(requiredBuild))")
            }
            return .ready(version: installedVersion)
        }
    }

    /// Compares dot-separated numeric version strings (e.g. "0.10.0" > "0.2.0", "0.1" == "0.1.0"),
    /// stripping `+build` metadata and ordering prereleases (e.g. "0.2.0-beta.1") before final releases ("0.2.0").
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftParts = splitVersion(lhs)
        let rightParts = splitVersion(rhs)
        let count = max(leftParts.core.count, rightParts.core.count)
        for index in 0..<count {
            let a = index < leftParts.core.count ? leftParts.core[index] : 0
            let b = index < rightParts.core.count ? rightParts.core[index] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        switch (leftParts.prerelease, rightParts.prerelease) {
        case (nil, nil):
            return .orderedSame
        case (.some, nil):
            return .orderedAscending
        case (nil, .some):
            return .orderedDescending
        case (.some(let lPre), .some(let rPre)):
            return lPre.compare(rPre, options: .numeric)
        }
    }

    private static func splitVersion(_ raw: String) -> (core: [Int], prerelease: String?) {
        let withoutBuild = raw.split(separator: "+", maxSplits: 1).first.map(String.init) ?? raw
        let parts = withoutBuild.split(separator: "-", maxSplits: 1)
        let core = (parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        let prerelease = parts.count > 1 ? String(parts[1]) : nil
        return (core, prerelease)
    }

    static func bundledInstallerURL(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: bundledInstallerName, withExtension: bundledInstallerExtension)
    }

    @MainActor
    static func openInstaller(at url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

/// Retains a `NotificationCenter` observer and removes it automatically on `deinit`.
final class NotificationObserverToken {
    private let center: NotificationCenter
    private let observer: NSObjectProtocol

    init(center: NotificationCenter = .default,
         name: Notification.Name,
         handler: @escaping @MainActor () -> Void) {
        self.center = center
        self.observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    deinit {
        center.removeObserver(observer)
    }
}

extension AppModel {
    var hasBundledDriverInstaller: Bool {
        DriverInstallChecker.bundledInstallerURL() != nil
    }

    func refreshDriverInstallState() {
        let next = DriverInstallChecker.inspect()
        if driverInstallState != next {
            driverInstallState = next
        }
        if !next.needsInstallOrUpdate {
            driverInstallError = nil
        }
    }

    func launchDriverInstaller() {
        guard let url = DriverInstallChecker.bundledInstallerURL() else {
            driverInstallError = "Bundled driver installer not found in this build. "
                + "Install using the SonarVoice installer package."
            return
        }
        if DriverInstallChecker.openInstaller(at: url) {
            driverInstallError = nil
        } else {
            driverInstallError = "Couldn’t open the SonarVoice Mic driver installer."
        }
    }

    func clearDriverInstallError() {
        driverInstallError = nil
    }
}
