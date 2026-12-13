import Foundation
import os.log

/// Per-microphone record: which EQ profile and input channel to use for a
/// Core Audio device UID. Auto-recalled when that mic is selected or appears.
public struct MicBinding: Codable, Equatable, Sendable, Hashable {
    public var deviceUID: String
    public var profileID: UUID
    public var channelMode: InputChannelMode

    public init(deviceUID: String, profileID: UUID, channelMode: InputChannelMode = .channel1) {
        self.deviceUID = deviceUID
        self.profileID = profileID
        self.channelMode = channelMode
    }
}

/// JSON file of UID → binding in Application Support/SonarVoice.
/// Call from the main thread (same as ProfileStore).
final class MicBindingStore {

    private let logger = Logger(subsystem: "com.sonarvoice.app", category: "MicBindings")
    let fileURL: URL

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    init(directory: URL? = nil) throws {
        let dir: URL
        if let directory {
            dir = directory
        } else {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true)
            dir = appSupport.appendingPathComponent("SonarVoice", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("MicBindings.json", isDirectory: false)
    }

    func loadAll() -> [String: MicBinding] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        do {
            let data = try Data(contentsOf: fileURL)
            let list = try decoder.decode([MicBinding].self, from: data)
            var map: [String: MicBinding] = [:]
            for binding in list { map[binding.deviceUID] = binding }
            return map
        } catch {
            logger.warning("Could not read mic bindings: \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    func save(_ bindings: [String: MicBinding]) throws {
        let list = Array(bindings.values).sorted { $0.deviceUID < $1.deviceUID }
        let data = try encoder.encode(list)
        try data.write(to: fileURL, options: .atomic)
    }

    func binding(forDeviceUID uid: String, in map: [String: MicBinding]) -> MicBinding? {
        map[uid]
    }
}
