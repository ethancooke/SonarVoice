import Foundation
import os.log

/// Complete persisted Voice FX rack state, macro positions, custom presets, and hotkey toggle (#14).
public struct PersistedVoiceFXState: Codable, Equatable, Sendable {
    public var settings: VoiceFXSettings
    public var macros: VoiceFXMacros
    public var activePresetID: UUID?
    public var customPresets: [VoiceFXPreset]
    public var hotkeysEnabled: Bool

    public init(
        settings: VoiceFXSettings = .neutral,
        macros: VoiceFXMacros = .neutral,
        activePresetID: UUID? = nil,
        customPresets: [VoiceFXPreset] = [],
        hotkeysEnabled: Bool = false
    ) {
        self.settings = settings
        self.macros = macros
        self.activePresetID = activePresetID
        self.customPresets = customPresets
        self.hotkeysEnabled = hotkeysEnabled
    }
}

/// Atomic JSON persistence for Voice FX settings and user character presets (#14).
///
/// Defaults to `~/Library/Application Support/SonarVoice/VoiceFX/VoiceFXState.json`.
public final class VoiceFXStore {

    private static let stateFileName = "VoiceFXState.json"
    private let logger = Logger(subsystem: "com.sonarvoice.app", category: "VoiceFXStore")

    public let directory: URL
    public var stateFileURL: URL {
        directory.appendingPathComponent(Self.stateFileName, isDirectory: false)
    }

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
    private let decoder = JSONDecoder()

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.directory = appSupport
                .appendingPathComponent("SonarVoice", isDirectory: true)
                .appendingPathComponent("VoiceFX", isDirectory: true)
        }
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        } catch {
            logger.error(
                "Could not create VoiceFX directory \(self.directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// Reads the persisted Voice FX state if present and valid; returns `nil` when absent or unreadable.
    public func load() -> PersistedVoiceFXState? {
        let url = stateFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return try decoder.decode(PersistedVoiceFXState.self, from: data)
        } catch {
            logger.warning(
                "Failed to decode VoiceFX state at \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    /// Atomically writes `state` as pretty-printed JSON on disk.
    public func save(_ state: PersistedVoiceFXState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(state)
        try data.write(to: stateFileURL, options: .atomic)
    }
}
