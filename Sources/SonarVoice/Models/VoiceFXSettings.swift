import Foundation

/// Reverb room character for Voice FX (#8 Space & Environment).
public enum VoiceReverbStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case cavern
    case cathedral
    case metalHelmet
    case smallRoom

    public var displayName: String {
        switch self {
        case .cavern:      "Dark Cavern"
        case .cathedral:   "Cathedral Hall"
        case .metalHelmet: "Metal Helmet"
        case .smallRoom:   "Tight Booth"
        }
    }

    public var defaultDecay: Double {
        switch self {
        case .cavern:      0.82
        case .cathedral:   0.78
        case .metalHelmet: 0.45
        case .smallRoom:   0.25
        }
    }

    public var defaultDamping: Double {
        switch self {
        case .cavern:      0.72
        case .cathedral:   0.35
        case .metalHelmet: 0.15
        case .smallRoom:   0.55
        }
    }

    public var defaultMix: Double {
        switch self {
        case .cavern:      0.28
        case .cathedral:   0.32
        case .metalHelmet: 0.30
        case .smallRoom:   0.14
        }
    }
}

/// Complete serializable state for the Voice FX rack (#1–#12).
/// Pure value type in `Models` (no UI framework imports).
public struct VoiceFXSettings: Codable, Equatable, Hashable, Sendable {
    // Master
    public var isEnabled: Bool
    public var globalMix: Double              // 0.0 ... 1.0

    // #10 Pre-FX Noise Gate / Downward Expander
    public var gateEnabled: Bool
    public var gateThresholdDB: Double        // -70.0 ... -15.0
    public var gateRatio: Double              // 1.5 ... 10.0
    public var gateAttackMs: Double           // 0.5 ... 20.0
    public var gateReleaseMs: Double          // 20.0 ... 500.0

    // #1 Pitch & Independent Formant + #2 Sub-Octave / Multi-Voice Layering
    public var pitchEnabled: Bool
    public var pitchSemitones: Double         // -12.0 ... +12.0
    public var formantShiftSemitones: Double  // -12.0 ... +12.0
    public var subOctaveMix: Double           // 0.0 ... 1.0 (-12 st layer)
    public var harmonySemitones: Double       // -12.0 ... +12.0
    public var harmonyMix: Double             // 0.0 ... 1.0
    public var pitchDryMix: Double            // 0.0 ... 1.0

    // #3 Saturation / Overdrive / Growl
    public var driveEnabled: Bool
    public var driveAmount: Double            // 0.0 ... 1.0
    public var driveTone: Double              // -1.0 (dark growl) ... +1.0 (bright radio)

    // #4 Ring Modulator
    public var ringModEnabled: Bool
    public var ringModFrequencyHz: Double     // 20.0 ... 800.0
    public var ringModMix: Double             // 0.0 ... 1.0

    // #5 Vocoder / Pitch-Locked Robotizer
    public var robotizeEnabled: Bool
    public var robotFrequencyHz: Double       // 55.0 ... 330.0
    public var robotMix: Double               // 0.0 ... 1.0

    // #6 Bitcrusher & Sample-Rate Reducer
    public var crusherEnabled: Bool
    public var bitDepth: Double               // 4.0 ... 16.0
    public var downsampleFactor: Int          // 1 ... 16
    public var crusherMix: Double             // 0.0 ... 1.0

    // #7 Chorus / Micro-Doubler
    public var chorusEnabled: Bool
    public var chorusRateHz: Double           // 0.1 ... 5.0
    public var chorusDepthMs: Double          // 1.0 ... 15.0
    public var chorusMix: Double              // 0.0 ... 1.0

    // #11 Vocal Compressor
    public var compressorEnabled: Bool
    public var compressorThresholdDB: Double  // -40.0 ... 0.0
    public var compressorRatio: Double        // 1.5 ... 12.0
    public var compressorAttackMs: Double     // 1.0 ... 50.0
    public var compressorReleaseMs: Double    // 30.0 ... 400.0
    public var compressorMakeupDB: Double     // 0.0 ... 18.0

    // #12 Dynamic De-Esser
    public var deEsserEnabled: Bool
    public var deEsserFrequencyHz: Double     // 4000.0 ... 9000.0
    public var deEsserThresholdDB: Double     // -45.0 ... -6.0
    public var deEsserMaxReductionDB: Double  // 0.0 ... 15.0

    // #8 Space Reverb
    public var reverbEnabled: Bool
    public var reverbStyle: VoiceReverbStyle
    public var reverbDecay: Double            // 0.1 ... 0.95
    public var reverbDamping: Double          // 0.0 ... 1.0
    public var reverbMix: Double              // 0.0 ... 0.75

    // #9 Delay / Slapback
    public var delayEnabled: Bool
    public var delayTimeMs: Double            // 15.0 ... 600.0
    public var delayFeedback: Double          // 0.0 ... 0.75
    public var delayMix: Double               // 0.0 ... 0.65

    public init(
        isEnabled: Bool = false,
        globalMix: Double = 1.0,
        gateEnabled: Bool = false,
        gateThresholdDB: Double = -48.0,
        gateRatio: Double = 4.0,
        gateAttackMs: Double = 2.0,
        gateReleaseMs: Double = 120.0,
        pitchEnabled: Bool = false,
        pitchSemitones: Double = 0.0,
        formantShiftSemitones: Double = 0.0,
        subOctaveMix: Double = 0.0,
        harmonySemitones: Double = -5.0,
        harmonyMix: Double = 0.0,
        pitchDryMix: Double = 0.0,
        driveEnabled: Bool = false,
        driveAmount: Double = 0.0,
        driveTone: Double = 0.0,
        ringModEnabled: Bool = false,
        ringModFrequencyHz: Double = 90.0,
        ringModMix: Double = 0.5,
        robotizeEnabled: Bool = false,
        robotFrequencyHz: Double = 110.0,
        robotMix: Double = 1.0,
        crusherEnabled: Bool = false,
        bitDepth: Double = 8.0,
        downsampleFactor: Int = 4,
        crusherMix: Double = 0.6,
        chorusEnabled: Bool = false,
        chorusRateHz: Double = 0.8,
        chorusDepthMs: Double = 6.0,
        chorusMix: Double = 0.35,
        compressorEnabled: Bool = false,
        compressorThresholdDB: Double = -18.0,
        compressorRatio: Double = 3.5,
        compressorAttackMs: Double = 5.0,
        compressorReleaseMs: Double = 100.0,
        compressorMakeupDB: Double = 3.0,
        deEsserEnabled: Bool = false,
        deEsserFrequencyHz: Double = 6200.0,
        deEsserThresholdDB: Double = -24.0,
        deEsserMaxReductionDB: Double = 6.0,
        reverbEnabled: Bool = false,
        reverbStyle: VoiceReverbStyle = .cavern,
        reverbDecay: Double = 0.65,
        reverbDamping: Double = 0.65,
        reverbMix: Double = 0.22,
        delayEnabled: Bool = false,
        delayTimeMs: Double = 110.0,
        delayFeedback: Double = 0.25,
        delayMix: Double = 0.18
    ) {
        self.isEnabled = isEnabled
        self.globalMix = globalMix
        self.gateEnabled = gateEnabled
        self.gateThresholdDB = gateThresholdDB
        self.gateRatio = gateRatio
        self.gateAttackMs = gateAttackMs
        self.gateReleaseMs = gateReleaseMs
        self.pitchEnabled = pitchEnabled
        self.pitchSemitones = pitchSemitones
        self.formantShiftSemitones = formantShiftSemitones
        self.subOctaveMix = subOctaveMix
        self.harmonySemitones = harmonySemitones
        self.harmonyMix = harmonyMix
        self.pitchDryMix = pitchDryMix
        self.driveEnabled = driveEnabled
        self.driveAmount = driveAmount
        self.driveTone = driveTone
        self.ringModEnabled = ringModEnabled
        self.ringModFrequencyHz = ringModFrequencyHz
        self.ringModMix = ringModMix
        self.robotizeEnabled = robotizeEnabled
        self.robotFrequencyHz = robotFrequencyHz
        self.robotMix = robotMix
        self.crusherEnabled = crusherEnabled
        self.bitDepth = bitDepth
        self.downsampleFactor = downsampleFactor
        self.crusherMix = crusherMix
        self.chorusEnabled = chorusEnabled
        self.chorusRateHz = chorusRateHz
        self.chorusDepthMs = chorusDepthMs
        self.chorusMix = chorusMix
        self.compressorEnabled = compressorEnabled
        self.compressorThresholdDB = compressorThresholdDB
        self.compressorRatio = compressorRatio
        self.compressorAttackMs = compressorAttackMs
        self.compressorReleaseMs = compressorReleaseMs
        self.compressorMakeupDB = compressorMakeupDB
        self.deEsserEnabled = deEsserEnabled
        self.deEsserFrequencyHz = deEsserFrequencyHz
        self.deEsserThresholdDB = deEsserThresholdDB
        self.deEsserMaxReductionDB = deEsserMaxReductionDB
        self.reverbEnabled = reverbEnabled
        self.reverbStyle = reverbStyle
        self.reverbDecay = reverbDecay
        self.reverbDamping = reverbDamping
        self.reverbMix = reverbMix
        self.delayEnabled = delayEnabled
        self.delayTimeMs = delayTimeMs
        self.delayFeedback = delayFeedback
        self.delayMix = delayMix
    }

    public static let neutral = VoiceFXSettings()

    /// Clamps every numeric parameter to its valid DSP domain.
    public func clamped() -> VoiceFXSettings {
        var copy = self
        copy.globalMix = min(max(copy.globalMix, 0.0), 1.0)
        copy.gateThresholdDB = min(max(copy.gateThresholdDB, -70.0), -15.0)
        copy.gateRatio = min(max(copy.gateRatio, 1.5), 10.0)
        copy.gateAttackMs = min(max(copy.gateAttackMs, 0.5), 20.0)
        copy.gateReleaseMs = min(max(copy.gateReleaseMs, 20.0), 500.0)
        copy.pitchSemitones = min(max(copy.pitchSemitones, -12.0), 12.0)
        copy.formantShiftSemitones = min(max(copy.formantShiftSemitones, -12.0), 12.0)
        copy.subOctaveMix = min(max(copy.subOctaveMix, 0.0), 1.0)
        copy.harmonySemitones = min(max(copy.harmonySemitones, -12.0), 12.0)
        copy.harmonyMix = min(max(copy.harmonyMix, 0.0), 1.0)
        copy.pitchDryMix = min(max(copy.pitchDryMix, 0.0), 1.0)
        copy.driveAmount = min(max(copy.driveAmount, 0.0), 1.0)
        copy.driveTone = min(max(copy.driveTone, -1.0), 1.0)
        copy.ringModFrequencyHz = min(max(copy.ringModFrequencyHz, 20.0), 800.0)
        copy.ringModMix = min(max(copy.ringModMix, 0.0), 1.0)
        copy.robotFrequencyHz = min(max(copy.robotFrequencyHz, 55.0), 330.0)
        copy.robotMix = min(max(copy.robotMix, 0.0), 1.0)
        copy.bitDepth = min(max(copy.bitDepth, 4.0), 16.0)
        copy.downsampleFactor = min(max(copy.downsampleFactor, 1), 16)
        copy.crusherMix = min(max(copy.crusherMix, 0.0), 1.0)
        copy.chorusRateHz = min(max(copy.chorusRateHz, 0.1), 5.0)
        copy.chorusDepthMs = min(max(copy.chorusDepthMs, 1.0), 15.0)
        copy.chorusMix = min(max(copy.chorusMix, 0.0), 1.0)
        copy.compressorThresholdDB = min(max(copy.compressorThresholdDB, -40.0), 0.0)
        copy.compressorRatio = min(max(copy.compressorRatio, 1.5), 12.0)
        copy.compressorAttackMs = min(max(copy.compressorAttackMs, 1.0), 50.0)
        copy.compressorReleaseMs = min(max(copy.compressorReleaseMs, 30.0), 400.0)
        copy.compressorMakeupDB = min(max(copy.compressorMakeupDB, 0.0), 18.0)
        copy.deEsserFrequencyHz = min(max(copy.deEsserFrequencyHz, 4000.0), 9000.0)
        copy.deEsserThresholdDB = min(max(copy.deEsserThresholdDB, -45.0), -6.0)
        copy.deEsserMaxReductionDB = min(max(copy.deEsserMaxReductionDB, 0.0), 15.0)
        copy.reverbDecay = min(max(copy.reverbDecay, 0.1), 0.95)
        copy.reverbDamping = min(max(copy.reverbDamping, 0.0), 1.0)
        copy.reverbMix = min(max(copy.reverbMix, 0.0), 0.75)
        copy.delayTimeMs = min(max(copy.delayTimeMs, 15.0), 600.0)
        copy.delayFeedback = min(max(copy.delayFeedback, 0.0), 0.75)
        copy.delayMix = min(max(copy.delayMix, 0.0), 0.65)
        return copy
    }
}

/// Four high-level macro sliders (#14) that scale a preset's character smoothly.
/// `0.5` represents the preset's authored baseline (`1.0x` scale) for `depth`,
/// `grit`, and `space`; `mix` maps directly `0.0 ... 1.0` to `globalMix`.
public struct VoiceFXMacros: Codable, Equatable, Hashable, Sendable {
    public var depth: Double   // 0.0 ... 1.0 (0.5 = authored pitch/formant/sub-octave)
    public var grit: Double    // 0.0 ... 1.0 (0.5 = authored drive/mod/crusher/chorus)
    public var space: Double   // 0.0 ... 1.0 (0.5 = authored reverb/delay)
    public var mix: Double     // 0.0 ... 1.0 (master wet/dry)

    public init(depth: Double = 0.5, grit: Double = 0.5, space: Double = 0.5, mix: Double = 1.0) {
        self.depth = depth
        self.grit = grit
        self.space = space
        self.mix = mix
    }

    public static let neutral = VoiceFXMacros()

    /// Applies macro scaling against a baseline `VoiceFXSettings` snapshot.
    public func applied(to base: VoiceFXSettings) -> VoiceFXSettings {
        var out = base
        let depthScale = max(0.0, depth * 2.0)   // 0.0 -> 0x, 0.5 -> 1x, 1.0 -> 2x
        let gritScale = max(0.0, grit * 2.0)
        let spaceScale = max(0.0, space * 2.0)

        out.pitchSemitones = base.pitchSemitones * depthScale
        out.formantShiftSemitones = base.formantShiftSemitones * depthScale
        out.subOctaveMix = base.subOctaveMix * depthScale
        out.harmonyMix = base.harmonyMix * depthScale
        if depth > 0.5, !base.pitchEnabled {
            // Allow pushing Depth above center on a clean preset to introduce sub-octave depth.
            out.pitchEnabled = true
            out.subOctaveMix = (depth - 0.5) * 0.8
            out.formantShiftSemitones = -(depth - 0.5) * 8.0
        }

        out.driveAmount = base.driveAmount * gritScale
        out.robotMix = base.robotMix * gritScale
        out.ringModMix = base.ringModMix * gritScale
        out.crusherMix = base.crusherMix * gritScale
        out.chorusMix = base.chorusMix * gritScale
        let hasTextureModule = base.driveEnabled
            || base.robotizeEnabled
            || base.ringModEnabled
            || base.crusherEnabled
            || base.chorusEnabled
        if grit > 0.5, !hasTextureModule {
            out.driveEnabled = true
            out.driveAmount = (grit - 0.5) * 0.9
        }

        out.reverbMix = base.reverbMix * spaceScale
        out.delayMix = base.delayMix * spaceScale
        if space > 0.5, !base.reverbEnabled, !base.delayEnabled {
            out.reverbEnabled = true
            out.reverbMix = (space - 0.5) * 0.5
        }

        out.globalMix = mix
        return out.clamped()
    }
}

/// Live dynamics attenuation telemetry (in positive dB of gain reduction).
public struct VoiceFXMeterSnapshot: Equatable, Sendable {
    public var gateReductionDB: Float
    public var compressorReductionDB: Float
    public var deEsserReductionDB: Float
    public var detectedPitchHz: Float

    public init(
        gateReductionDB: Float = 0,
        compressorReductionDB: Float = 0,
        deEsserReductionDB: Float = 0,
        detectedPitchHz: Float = 0
    ) {
        self.gateReductionDB = gateReductionDB
        self.compressorReductionDB = compressorReductionDB
        self.deEsserReductionDB = deEsserReductionDB
        self.detectedPitchHz = detectedPitchHz
    }

    public static let zero = VoiceFXMeterSnapshot()
}

/// State of the 5-second Self-Check Voice Preview (#13).
public enum VoicePreviewStatus: Equatable, Sendable {
    case idle
    case recording(progress: Double)
    case ready(durationSeconds: Double)
    case playing(progress: Double)
}

/// Stable UUIDs for built-in Voice FX character presets (kept completely separate
/// from `FactoryPresetID` mic-correction EQ baselines).
public enum VoiceFXPresetID {
    public static let cleanStudio     = UUID(uuidString: "22222222-2222-2222-2222-222222220001")!
    public static let ancientDragon   = UUID(uuidString: "22222222-2222-2222-2222-222222220002")!
    public static let caveGiant       = UUID(uuidString: "22222222-2222-2222-2222-222222220003")!
    public static let deepBaritone    = UUID(uuidString: "22222222-2222-2222-2222-222222220004")!
    public static let sciFiCyborg     = UUID(uuidString: "22222222-2222-2222-2222-222222220005")!
    public static let dalekMech       = UUID(uuidString: "22222222-2222-2222-2222-222222220006")!
    public static let tacticalRadio   = UUID(uuidString: "22222222-2222-2222-2222-222222220007")!
    public static let retroIntercom   = UUID(uuidString: "22222222-2222-2222-2222-222222220008")!
    public static let etherealLegion  = UUID(uuidString: "22222222-2222-2222-2222-222222220009")!
    public static let spriteChipmunk  = UUID(uuidString: "22222222-2222-2222-2222-222222220010")!
}

/// Serializable character voice preset (#14).
public struct VoiceFXPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var tagline: String
    public var iconName: String
    public var settings: VoiceFXSettings
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        tagline: String,
        iconName: String = "waveform",
        settings: VoiceFXSettings,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.iconName = iconName
        self.settings = settings
        self.isBuiltIn = isBuiltIn
    }

    public static let builtInPresets: [VoiceFXPreset] = [
        VoiceFXPreset(
            id: VoiceFXPresetID.cleanStudio,
            name: "Clean Broadcast Dynamics",
            tagline: "Noise gate, smooth vocal compressor, and dynamic de-esser — natural pitch",
            iconName: "mic.badge.plus",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                gateThresholdDB: -48,
                compressorEnabled: true,
                compressorThresholdDB: -18,
                compressorRatio: 3.0,
                compressorMakeupDB: 3.0,
                deEsserEnabled: true,
                deEsserFrequencyHz: 6400,
                deEsserThresholdDB: -24,
                deEsserMaxReductionDB: 6.0
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.ancientDragon,
            name: "Ancient Dragon",
            tagline: "Layered sub-octave rumble, giant throat formants, guttural growl, and dark cavern",
            iconName: "flame.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                gateThresholdDB: -46,
                pitchEnabled: true,
                pitchSemitones: -4.5,
                formantShiftSemitones: -6.0,
                subOctaveMix: 0.58,
                harmonySemitones: -7.0,
                harmonyMix: 0.22,
                pitchDryMix: 0.16,
                driveEnabled: true,
                driveAmount: 0.36,
                driveTone: -0.45,
                compressorEnabled: true,
                compressorThresholdDB: -20,
                compressorRatio: 4.5,
                compressorMakeupDB: 4.5,
                deEsserEnabled: true,
                reverbEnabled: true,
                reverbStyle: .cavern,
                reverbDecay: 0.78,
                reverbDamping: 0.80,
                reverbMix: 0.26
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.caveGiant,
            name: "Colossal Titan",
            tagline: "Deep -7 semitone drop with massive vocal tract shift and echoing stone hall",
            iconName: "mountain.2.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                pitchEnabled: true,
                pitchSemitones: -7.0,
                formantShiftSemitones: -8.0,
                subOctaveMix: 0.45,
                pitchDryMix: 0.10,
                driveEnabled: true,
                driveAmount: 0.20,
                driveTone: -0.60,
                compressorEnabled: true,
                compressorThresholdDB: -18,
                compressorRatio: 4.0,
                compressorMakeupDB: 4.0,
                reverbEnabled: true,
                reverbStyle: .cavern,
                reverbDecay: 0.80,
                reverbDamping: 0.75,
                reverbMix: 0.24,
                delayEnabled: true,
                delayTimeMs: 145,
                delayFeedback: 0.20,
                delayMix: 0.14
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.deepBaritone,
            name: "Movie Trailer Baritone",
            tagline: "Subtle pitch & throat lowering with warm saturation and broadcast compression",
            iconName: "theatermasks.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                pitchEnabled: true,
                pitchSemitones: -2.5,
                formantShiftSemitones: -2.5,
                subOctaveMix: 0.18,
                pitchDryMix: 0.15,
                driveEnabled: true,
                driveAmount: 0.15,
                driveTone: -0.20,
                compressorEnabled: true,
                compressorThresholdDB: -19,
                compressorRatio: 4.0,
                compressorMakeupDB: 4.0,
                deEsserEnabled: true
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.sciFiCyborg,
            name: "Sci-Fi Cyborg",
            tagline: "Readable robotic vocoder blend with subtle micro-doubler and metallic helmet sheen",
            iconName: "cpu.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                robotizeEnabled: true,
                robotFrequencyHz: 120,
                robotMix: 0.56,
                chorusEnabled: true,
                chorusRateHz: 1.0,
                chorusDepthMs: 4.5,
                chorusMix: 0.28,
                compressorEnabled: true,
                compressorMakeupDB: 6.5,
                deEsserEnabled: true,
                reverbEnabled: true,
                reverbStyle: .metalHelmet,
                reverbDecay: 0.32,
                reverbDamping: 0.25,
                reverbMix: 0.15
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.dalekMech,
            name: "Mech Exterminator",
            tagline: "Classic 42 Hz metallic ring modulator balanced for clear, punchy speech",
            iconName: "bolt.shield.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                driveEnabled: true,
                driveAmount: 0.28,
                driveTone: 0.30,
                ringModEnabled: true,
                ringModFrequencyHz: 42.0,
                ringModMix: 0.52,
                compressorEnabled: true,
                compressorMakeupDB: 3.5,
                reverbEnabled: true,
                reverbStyle: .metalHelmet,
                reverbDecay: 0.30,
                reverbDamping: 0.20,
                reverbMix: 0.14
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.tacticalRadio,
            name: "Tactical Walkie-Talkie",
            tagline: "Crisp bright radio saturation and light comms grit that stays clear in calls",
            iconName: "antenna.radiowaves.left.and.right",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                gateThresholdDB: -42,
                driveEnabled: true,
                driveAmount: 0.38,
                driveTone: 0.55,
                crusherEnabled: true,
                bitDepth: 11.0,
                downsampleFactor: 2,
                crusherMix: 0.38,
                compressorEnabled: true,
                compressorThresholdDB: -22,
                compressorRatio: 5.5,
                compressorMakeupDB: 6.5,
                reverbEnabled: true,
                reverbStyle: .smallRoom,
                reverbDecay: 0.20,
                reverbDamping: 0.40,
                reverbMix: 0.10
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.retroIntercom,
            name: "8-Bit Retro Comms",
            tagline: "Readable 8-bit console crunch and classic sample-rate aliasing without mud",
            iconName: "arcade.stick.console.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                driveEnabled: true,
                driveAmount: 0.22,
                driveTone: 0.45,
                crusherEnabled: true,
                bitDepth: 7.5,
                downsampleFactor: 3,
                crusherMix: 0.55,
                compressorEnabled: true,
                compressorThresholdDB: -20,
                compressorRatio: 4.5,
                compressorMakeupDB: 3.5
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.etherealLegion,
            name: "Ethereal Hive Mind",
            tagline: "Dual-harmony layering, lush chorus doubler, cathedral shimmer, and echo",
            iconName: "sparkles",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                pitchEnabled: true,
                pitchSemitones: 0.0,
                formantShiftSemitones: 1.5,
                subOctaveMix: 0.25,
                harmonySemitones: 7.0,
                harmonyMix: 0.35,
                pitchDryMix: 0.65,
                chorusEnabled: true,
                chorusRateHz: 0.65,
                chorusDepthMs: 8.5,
                chorusMix: 0.50,
                compressorEnabled: true,
                compressorMakeupDB: 6.0,
                reverbEnabled: true,
                reverbStyle: .cathedral,
                reverbDecay: 0.82,
                reverbDamping: 0.35,
                reverbMix: 0.32,
                delayEnabled: true,
                delayTimeMs: 220,
                delayFeedback: 0.32,
                delayMix: 0.20
            ),
            isBuiltIn: true
        ),
        VoiceFXPreset(
            id: VoiceFXPresetID.spriteChipmunk,
            name: "Hyper Sprite",
            tagline: "Bright +7 semitone pitch lift with smaller vocal-tract formants",
            iconName: "hare.fill",
            settings: VoiceFXSettings(
                isEnabled: true,
                gateEnabled: true,
                pitchEnabled: true,
                pitchSemitones: 7.0,
                formantShiftSemitones: 5.0,
                compressorEnabled: true,
                deEsserEnabled: true
            ),
            isBuiltIn: true
        ),
    ]
}
