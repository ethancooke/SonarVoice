import Foundation

/// Stable identities for the built-in factory presets. These UUIDs are the
/// on-disk keys — never change them once shipped, or reset/sync will orphan files.
enum FactoryPresetID {
    static let flat = UUID(uuidString: "11111111-1111-1111-1111-111111110001")!
    static let dynamicBroadcast = UUID(uuidString: "11111111-1111-1111-1111-111111110002")!
    static let condenserDeHarsh = UUID(uuidString: "11111111-1111-1111-1111-111111110003")!
    static let laptopCleanup = UUID(uuidString: "11111111-1111-1111-1111-111111110004")!
    static let headsetBluetooth = UUID(uuidString: "11111111-1111-1111-1111-111111110005")!
    static let rumblePlosive = UUID(uuidString: "11111111-1111-1111-1111-111111110006")!
}

/// Represents a complete, serializable EQ configuration.
/// This is the canonical model for persistence, import/export, A/B, and
/// communication with the audio engine.
public struct EQProfile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var preamp: Double          // dB, applied before the band filters
    public var bands: [EQBand]
    public var isFavorite: Bool
    public var sourceAttribution: String?
    public var notes: String?
    /// Built-in factory preset shipped with the app. Factory presets cannot be
    /// deleted or renamed; edits are allowed but can be reset to the canonical
    /// definition in `EQProfile.factoryPresets`.
    public var isFactory: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        preamp: Double = 0.0,
        bands: [EQBand] = [],
        isFavorite: Bool = false,
        sourceAttribution: String? = nil,
        notes: String? = nil,
        isFactory: Bool = false
    ) {
        self.id = id
        self.name = name
        self.preamp = preamp
        self.bands = bands
        self.isFavorite = isFavorite
        self.sourceAttribution = sourceAttribution
        self.notes = notes
        self.isFactory = isFactory
    }

    /// A completely neutral (unity) profile.
    public static let flat: EQProfile = factoryPresets.first(where: { $0.id == FactoryPresetID.flat })!

    /// Legacy names from the SonarForge hearing-oriented catalog, removed here.
    static let obsoleteFactoryNames = [
        "Bass Boost", "Treble Boost", "Smile Curve", "Mid Scoop", "Vocal Presence",
        "Telephone", "Loudness", "Rock", "Filter Showcase", "Sonar Wave", "Mid Cut",
    ]

    /// Mic-correction baselines (not voice effects). Preamp is auto-set to
    /// cancel the largest positive boost so the chain does not clip on peaks.
    public static let factoryPresets: [EQProfile] = {
        let list: [(UUID, String, [EQBand], String)] = [
            (FactoryPresetID.flat, "Flat", [],
             "Unity reference — no EQ applied"),
            (FactoryPresetID.dynamicBroadcast, "Dynamic/Broadcast Mic",
             [
                EQBand(type: .highPass, frequency: 80, gain: 0, q: 0.707),
                EQBand(type: .peaking, frequency: 250, gain: -2, q: 1.0),
                EQBand(type: .peaking, frequency: 3500, gain: 2.5, q: 1.2),
                EQBand(type: .peaking, frequency: 7500, gain: -2, q: 2.0),
             ],
             "Typical dynamic / broadcast mic — rumble HPF, less mud, presence, mild de-ess"),
            (FactoryPresetID.condenserDeHarsh, "Condenser De-Harsh",
             [
                EQBand(type: .highPass, frequency: 60, gain: 0, q: 0.707),
                EQBand(type: .peaking, frequency: 200, gain: -1.5, q: 0.9),
                EQBand(type: .peaking, frequency: 5000, gain: -3.5, q: 1.6),
                EQBand(type: .highShelf, frequency: 12000, gain: -1.5, q: 0.707),
             ],
             "Condenser harshness — cut 5 kHz bite and a little air"),
            (FactoryPresetID.laptopCleanup, "Built-in Laptop Mic Cleanup",
             [
                EQBand(type: .highPass, frequency: 120, gain: 0, q: 0.707),
                EQBand(type: .peaking, frequency: 450, gain: -4, q: 1.1),
                EQBand(type: .peaking, frequency: 2800, gain: 3, q: 1.2),
                EQBand(type: .peaking, frequency: 8000, gain: -2.5, q: 1.8),
             ],
             "Built-in laptop mics — cut boxiness, add speech presence, tame hiss"),
            (FactoryPresetID.headsetBluetooth, "Headset/Bluetooth Clarity",
             [
                EQBand(type: .highPass, frequency: 90, gain: 0, q: 0.707),
                EQBand(type: .peaking, frequency: 300, gain: -2, q: 1.0),
                EQBand(type: .peaking, frequency: 2500, gain: 3, q: 1.1),
                EQBand(type: .highShelf, frequency: 8000, gain: 1.5, q: 0.707),
             ],
             "Headset / Bluetooth mics — less mud, speech clarity, a little air"),
            (FactoryPresetID.rumblePlosive, "Rumble & Plosive Cut",
             [
                EQBand(type: .highPass, frequency: 100, gain: 0, q: 0.9),
                EQBand(type: .lowShelf, frequency: 150, gain: -4, q: 0.707),
             ],
             "Steep rumble and plosive cut — HPF + low-shelf"),
        ]
        return list.map { id, name, bands, notes in
            factory(id: id, name: name, preamp: GainMath.autoPreampDB(for: bands), bands: bands, notes: notes)
        }
    }()

    /// Returns the canonical factory definition for a built-in preset id.
    public static func canonicalFactory(id: UUID) -> EQProfile? {
        factoryPresets.first { $0.id == id }
    }

    /// Convenience for creating a new user profile.
    public static func newUserProfile(name: String = "New Profile") -> EQProfile {
        EQProfile(
            id: UUID(),
            name: name,
            preamp: 0.0,
            bands: [],
            isFavorite: false,
            sourceAttribution: nil,
            notes: nil,
            isFactory: false
        )
    }

    /// Whether this profile's EQ content differs from the shipped factory default.
    public func differsFromFactoryDefault() -> Bool {
        guard isFactory, let canonical = Self.canonicalFactory(id: id) else { return false }
        if preamp != canonical.preamp || notes != canonical.notes { return true }
        guard bands.count == canonical.bands.count else { return true }
        return !zip(bands, canonical.bands).allSatisfy { $0.hasSameParameters(as: $1) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, preamp, bands, isFavorite, sourceAttribution, notes, isFactory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        preamp = try container.decode(Double.self, forKey: .preamp)
        bands = try container.decode([EQBand].self, forKey: .bands)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        sourceAttribution = try container.decodeIfPresent(String.self, forKey: .sourceAttribution)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        isFactory = try container.decodeIfPresent(Bool.self, forKey: .isFactory) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(preamp, forKey: .preamp)
        try container.encode(bands, forKey: .bands)
        try container.encode(isFavorite, forKey: .isFavorite)
        try container.encodeIfPresent(sourceAttribution, forKey: .sourceAttribution)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encode(isFactory, forKey: .isFactory)
    }

    private static func factory(
        id: UUID,
        name: String,
        preamp: Double = 0,
        bands: [EQBand],
        notes: String
    ) -> EQProfile {
        EQProfile(
            id: id,
            name: name,
            preamp: preamp,
            bands: bands,
            isFavorite: false,
            sourceAttribution: nil,
            notes: notes,
            isFactory: true
        )
    }
}

public struct EQBand: Codable, Hashable, Sendable {
    public var id: UUID
    public var type: FilterType
    public var frequency: Double   // Hz
    public var gain: Double        // dB
    public var q: Double           // Quality factor (bandwidth control)

    public init(id: UUID = UUID(), type: FilterType = .peaking, frequency: Double = 1000, gain: Double = 0, q: Double = 1.0) {
        self.id = id
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
    }

    /// Equality of the audible parameters, ignoring the band's identity.
    public func hasSameParameters(as other: EQBand) -> Bool {
        type == other.type && frequency == other.frequency && gain == other.gain && q == other.q
    }
}

public enum FilterType: String, Codable, CaseIterable, Hashable, Sendable {
    case peaking
    case lowShelf
    case highShelf
    case lowPass
    case highPass
    case notch

    public var displayName: String {
        switch self {
        case .peaking:   "Peaking"
        case .lowShelf:  "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowPass:   "Low Pass"
        case .highPass:  "High Pass"
        case .notch:     "Notch"
        }
    }

    /// Short voice-focused tooltip explaining what this filter shape does on a mic signal.
    public var voiceHelp: String {
        switch self {
        case .peaking:
            "Peaking (Bell): boosts or cuts a focused region around this frequency — e.g. tame mud or add speech clarity."
        case .lowShelf:
            "Low Shelf: smoothly lifts or reduces all low frequencies below this point — e.g. trim proximity boom or add warmth."
        case .highShelf:
            "High Shelf: smoothly lifts or reduces all highs above this point — e.g. brighten a dark mic or soften hiss."
        case .highPass:
            "High Pass (Low Cut): removes rumble, AC hum, and plosive thumps below this frequency."
        case .lowPass:
            "Low Pass (High Cut): rolls off high-frequency hiss or harshness above this frequency."
        case .notch:
            "Notch: surgically cuts a narrow hum, whistle, or room resonance at this exact frequency."
        }
    }
}
