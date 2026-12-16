import SwiftUI

struct VoiceFXCard<Content: View>: View {
    let title: String
    let iconName: String
    var helpText: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(title, systemImage: iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if helpText != nil {
                    Image(systemName: "questionmark.circle")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .help(helpText ?? "")

            content()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct VoiceFXModuleSection<Badge: View, Content: View>: View {
    let controller: VoiceFXController
    let title: String
    let keyPath: WritableKeyPath<VoiceFXSettings, Bool>
    var helpText: String?
    let badge: Badge
    @ViewBuilder let content: () -> Content

    init(
        controller: VoiceFXController,
        title: String,
        keyPath: WritableKeyPath<VoiceFXSettings, Bool>,
        helpText: String? = nil,
        badge: Badge,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.controller = controller
        self.title = title
        self.keyPath = keyPath
        self.helpText = helpText
        self.badge = badge
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle(title, isOn: Binding(
                    get: { controller.settings[keyPath: keyPath] },
                    set: { val in controller.mutateSettings { $0[keyPath: keyPath] = val } }
                ))
                .font(.subheadline.weight(.medium))

                Spacer(minLength: 4)
                badge
            }
            .contentShape(Rectangle())
            .help(helpText ?? "")

            VStack(spacing: 4) { content() }
                .opacity(controller.settings[keyPath: keyPath] ? 1.0 : 0.55)
        }
    }
}

extension VoiceFXModuleSection where Badge == EmptyView {
    init(
        controller: VoiceFXController,
        title: String,
        keyPath: WritableKeyPath<VoiceFXSettings, Bool>,
        helpText: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            controller: controller,
            title: title,
            keyPath: keyPath,
            helpText: helpText,
            badge: EmptyView(),
            content: content
        )
    }
}

/// Leaf badge isolating 10 Hz meter reads from parent slider cards.
struct VoiceFXMeterBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(.caption2, design: .monospaced).weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

struct VoiceFXSliderSpec {
    let label: String
    let range: ClosedRange<Double>
    let format: (Double) -> String
    let helpText: String

    init(
        _ label: String,
        _ range: ClosedRange<Double>,
        _ format: @escaping (Double) -> String,
        help: String
    ) {
        self.label = label
        self.range = range
        self.format = format
        self.helpText = help
    }
}

struct VoiceFXSettingSlider: View {
    let controller: VoiceFXController
    let keyPath: WritableKeyPath<VoiceFXSettings, Double>
    let spec: VoiceFXSliderSpec

    init(
        _ controller: VoiceFXController,
        _ keyPath: WritableKeyPath<VoiceFXSettings, Double>,
        _ spec: VoiceFXSliderSpec
    ) {
        self.controller = controller
        self.keyPath = keyPath
        self.spec = spec
    }

    var body: some View {
        VoiceFXSliderRow(
            value: controller.settings[keyPath: keyPath],
            spec: spec,
            onChange: { val, persist in
                controller.mutateSettings(persist: persist) { $0[keyPath: keyPath] = val }
            }
        )
    }
}

/// Leaf slider row with local `@State` drag isolation (`AGENTS.md`):
/// applies live DSP edits while dragging (`persist = false`) and writes JSON
/// only when the drag gesture finishes (`persist = true`).
struct VoiceFXSliderRow: View {
    let value: Double
    let spec: VoiceFXSliderSpec
    let onChange: (Double, Bool) -> Void

    @State private var draftValue: Double
    @State private var isDragging = false

    init(
        value: Double,
        spec: VoiceFXSliderSpec,
        onChange: @escaping (Double, Bool) -> Void
    ) {
        self.value = value
        self.spec = spec
        self.onChange = onChange
        self._draftValue = State(initialValue: value)
    }

    var body: some View {
        let displayValue = isDragging ? draftValue : value
        HStack(spacing: 8) {
            Text(spec.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 114, alignment: .leading)
            Slider(value: sliderBinding, in: spec.range, onEditingChanged: handleEditingChanged)
                .controlSize(.small)
                .accessibilityLabel(spec.label)
            Text(spec.format(displayValue))
                .font(.caption.monospacedDigit())
                .frame(width: 60, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .help(spec.helpText)
        .onAppear { draftValue = value }
        .onChange(of: value) { _, next in
            if !isDragging { draftValue = next }
        }
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { isDragging ? draftValue : value },
            set: { newValue in
                draftValue = newValue
                onChange(newValue, false)
            }
        )
    }

    private func handleEditingChanged(_ editing: Bool) {
        isDragging = editing
        if !editing { onChange(draftValue, true) }
    }
}

enum VoiceFXFormat {
    static let percent: (Double) -> String = { "\(Int(($0 * 100.0).rounded()))%" }
    static let macroScale: (Double) -> String = { "\(Int(($0 * 200.0).rounded()))%" }
    static let semitones: (Double) -> String = { String(format: "%+.1f st", $0) }
    static let decibelsInt: (Double) -> String = { String(format: "%.0f dB", $0) }
    static let decibelsTenths: (Double) -> String = { String(format: "%.1f dB", $0) }
    static let positiveDB: (Double) -> String = { String(format: "+%.1f dB", $0) }
    static let millisecondsInt: (Double) -> String = { String(format: "%.0f ms", $0) }
    static let millisecondsTenths: (Double) -> String = { String(format: "%.1f ms", $0) }
    static let hertzInt: (Double) -> String = { String(format: "%.0f Hz", $0) }
    static let hertzDecimal: (Double) -> String = { String(format: "%.2f Hz", $0) }
    static let ratio: (Double) -> String = { String(format: "%.1f:1", $0) }
    static let signedTone: (Double) -> String = { String(format: "%+.2f", $0) }
    static let bits: (Double) -> String = { String(format: "%.1f-bit", $0) }
    static let downsample: (Double) -> String = { "\(Int($0.rounded()))×" }
}

/// Beginner-friendly educational tooltips for every Voice FX card, module, and slider.
enum VoiceFXHelp {
    // Card headers
    static let headerCard =
        "Master switch and character presets for the Voice FX chain. "
        + "Runs before Parametric EQ; when Off, SonarVoice stays zero-latency pure Mic EQ."
    static let previewCard =
        "Audition your voice safely before joining a call. "
        + "The 5-second Voice Check records strictly into temporary RAM (never saved to disk) and auto-plays back."
    static let macroCard =
        "Four big character knobs that scale the active preset smoothly. "
        + "100% is the preset’s default balance; push higher to exaggerate or pull lower to make speech cleaner."
    static let pitchCard =
        "Changes your voice’s musical pitch, virtual throat size (formants), and layered sub-octave voices. "
        + "For deep monster/dragon voices, combine moderate Pitch (-3 to -6 st) with Formant (-4 to -8 st) and Sub-Octave (40–60%)."
    static let dynamicsCard =
        "Studio cleanup and volume control around your effects. "
        + "Gate silences background fans before FX, Compressor keeps growls and loud lines even, and De-Esser tames sharp “s” sounds."
    static let textureCard =
        "Adds vocal grit, robotic synthesis, metallic buzz, retro comms crunch, or multi-voice chorus thickness. "
        + "Tip: keep Mix around 30–60% so your spoken words stay crisp and easy to understand."
    static let spaceCard =
        "Places your voice in a physical environment (cave, cathedral, helmet, or booth) or adds slapback echo. "
        + "Keep Mix modest (10–30%) so your voice sounds huge without washing out speech."
    static let hotkeysFooter =
        "Trigger Voice FX, record a 5s Voice Check, or switch your top 5 character presets from any app or game."

    // Macros
    static let macroDepth =
        "Scales Pitch, Throat Formant, and Sub-Octave intensity together. "
        + "Try 100% for the preset default, 120–150% for a deeper creature voice, or 50–80% for lighter daily calls."
    static let macroGrit =
        "Scales Growl Overdrive, Ring Mod, Bitcrusher, and Chorus intensity. "
        + "Pull down (50–80%) if words get too crunchy; push up (120–160%) for heavier distortion or sci-fi texture."
    static let macroSpace =
        "Scales Reverb and Echo wetness. "
        + "Keep at 60–110% for clear voice chat; push to 130–180% for dramatic cave or cathedral atmosphere."
    static let macroMix =
        "Master Wet/Dry blend for the entire Voice FX rack. "
        + "100% is full character effect; 40–70% blends your natural mic voice back in for extra clarity."

    // Pitch & Layering (#1, #2)
    static let pitchSection =
        "Enables real-time pitch shifting, vocal-tract formant warping, and octave/harmony layering."
    static let pitchSemitones =
        "Shifts vocal pitch in semitones (-12 = 1 octave down, +12 = 1 octave up). "
        + "Try -2 to -3.5 st for a deep human baritone, -4 to -7 st for a dragon/giant, or +5 to +8 st for a bright sprite."
    static let formantShift =
        "Changes perceived throat and chest size independently of pitch. "
        + "Negative (-3 to -8 st) sounds larger and more cavernous; positive (+2 to +6 st) sounds smaller and lighter."
    static let subOctave =
        "Blends a full octave-down (-12 st) rumble underneath your voice. "
        + "Try 15–30% for subtle movie-trailer weight, or 45–65% for a terrifying dragon/demon chest roar."
    static let harmonySemitones =
        "Pitch offset for an optional second layered voice. "
        + "Try -7 st (down a fifth) for dark demonic layering, or +7 st (up a fifth) for an ethereal choir effect."
    static let harmonyMix =
        "Volume of the second harmony voice layer. "
        + "15–35% adds thick multi-voice presence without blurring consonants."
    static let pitchDry =
        "Blends your unprocessed voice back alongside the shifted layers. "
        + "Adding 10–25% dry voice keeps consonants crisp and intelligible during heavy monster pitch drops."

    // Dynamics (#10, #11, #12)
    static let gateSection =
        "Cuts room fans, keyboard clicks, and mic hiss when you aren’t speaking — prevents FX from amplifying background noise."
    static let gateThreshold =
        "Volume below which the gate closes. "
        + "Set just above your room’s quiet background noise (typically -52 to -40 dB) so soft words aren’t cut off."
    static let gateRelease =
        "How smoothly the gate fades out after you stop talking. "
        + "100–200 ms feels natural on speech; shorter (40–80 ms) gives a tighter radio cut-off."
    static let compressorSection =
        "Evens out quiet whispers and loud shouts so your voice stays full, punchy, and consistent in calls."
    static let compressorThreshold =
        "Level where compression starts reducing peaks. "
        + "Aim for -22 to -16 dB so normal speech shows roughly -3 to -6 dB of GR."
    static let compressorRatio =
        "How strongly peaks above threshold are tamed. "
        + "2.5:1–4:1 is smooth broadcast polish; 5:1–8:1 gives a punchy, compressed radio or monster roar feel."
    static let compressorMakeup =
        "Brings overall loudness back up after compression. "
        + "Start at +2 to +5 dB (roughly matching your average GR)."
    static let deEsserSection =
        "Dynamically softens harsh “s”, “sh”, and “t” bursts only when they happen, without dulling the rest of your voice."
    static let deEsserFreq =
        "Target frequency for sibilance detection. "
        + "Most voices peak around 5500–7500 Hz (lower voices ~5500–6200 Hz, brighter mics ~6500–7500 Hz)."
    static let deEsserThreshold =
        "Sensitivity of the sibilance detector. "
        + "Lower toward -28 dB if “s” sounds still pierce; raise toward -18 dB if speech sounds lispy."
    static let deEsserMaxCut =
        "Maximum dB attenuation applied to sharp “s” bursts. "
        + "4–7 dB is natural and transparent; 8–12 dB tames very harsh condenser mics."

    // Texture (#3–#7)
    static let driveSection =
        "Adds warm tube-like harmonic grit or guttural monster growl."
    static let driveAmount =
        "Amount of saturation/overdrive. "
        + "10–25% adds subtle radio warmth; 30–50% adds guttural dragon growl or walkie-talkie crunch; above 65% gets heavily distorted."
    static let driveTone =
        "Shapes the tonal tilt of the overdrive. "
        + "Negative (-0.3 to -0.7) keeps growl dark and chesty; positive (+0.3 to +0.7) creates a bright, tinny radio bite."
    static let vocoderSection =
        "Replaces your vocal-cord pitch with a synthesized robot tone while keeping your mouth’s vowel shape."
    static let vocoderPitch =
        "Fixed musical pitch of the robot carrier. "
        + "85–130 Hz sounds like a deep cyborg/android; 150–240 Hz sounds like a lighter synthetic AI."
    static let vocoderMix =
        "Blend between your natural voice and the 8-band vocoder. "
        + "45–65% gives an unmistakable cyborg tone while keeping words easy to understand."
    static let ringModSection =
        "Multiplies your voice by a sine oscillator for classic sci-fi Dalek, mech, and alien metallic buzz."
    static let ringModFreq =
        "Oscillator frequency in Hz. "
        + "30–55 Hz creates classic rumbling mech/Dalek buzz; 80–220 Hz creates hollow sci-fi alien resonance."
    static let ringModMix =
        "Depth of ring modulation. "
        + "40–60% delivers strong metallic character without losing speech clarity."
    static let crusherSection =
        "Lowers bit depth and sample rate for retro 8-bit console, intercom, or lo-fi radio textures."
    static let crusherBits =
        "Bit resolution of each sample (lower = grittier quantization noise). "
        + "7–10 bit gives authentic retro crunch; below 6 bit becomes heavily noisy."
    static let crusherDownsample =
        "Sample-and-hold decimation factor (higher = stronger retro aliasing). "
        + "2×–4× keeps words clear with classic retro sparkle; 6×+ becomes extreme lo-fi."
    static let crusherMix =
        "Blend of crushed audio with your clean signal. "
        + "35–60% adds crisp retro texture while keeping every syllable readable."
    static let chorusSection =
        "Layers gently detuned micro-delayed copies of your voice for a wider cyborg, chorus, or hive-mind legion sound."
    static let chorusRate =
        "Modulation speed of the voice doubler. "
        + "0.4–1.2 Hz is smooth and ethereal; 2–4 Hz adds noticeable sci-fi wobble."
    static let chorusDepth =
        "Delay sweep width in milliseconds. "
        + "4–8 ms thickens vocals cleanly; 10–15 ms creates a dramatic detuned multi-voice swirl."
    static let chorusMix =
        "Amount of chorus doubling. "
        + "25–45% thickens cyborgs or ethereal voices cleanly."

    // Space (#8, #9)
    static let reverbSection =
        "Adds realistic room reflections — Dark Cavern for dragons/giants, Cathedral for ethereal voices, "
        + "Metal Helmet for armor/cyborgs, Tight Booth for radio."
    static let reverbDecay =
        "How long reflections ring out. "
        + "20–40% for tight booths/helmets; 70–85% for huge caverns and cathedrals."
    static let reverbDamping =
        "How quickly bright highs fade inside the reverb tail. "
        + "Higher (65–85%) creates a dark stone cave; lower (15–35%) gives a bright metallic helmet or hall."
    static let reverbMix =
        "Wet reverb blend. "
        + "12–28% sells scale cleanly on voice chat without drowning out words."
    static let delaySection =
        "Adds a distinct slapback or repeating echo for stadium PA, giant cavern, or ghostly voices."
    static let delayTime =
        "Time before the echo repeats. "
        + "70–140 ms gives a cavernous slapback; 180–300 ms creates a clear dramatic echo."
    static let delayFeedback =
        "How many times the echo repeats. "
        + "15–35% gives 1–3 clean echoes without muddying the next sentence."
    static let delayMix =
        "Echo volume. "
        + "10–25% adds depth while keeping your primary voice upfront."
}

extension VoiceFXSliderSpec {
    // Macros
    static let macroDepth = VoiceFXSliderSpec("Depth & Octave", 0.0...1.0, VoiceFXFormat.macroScale, help: VoiceFXHelp.macroDepth)
    static let macroGrit = VoiceFXSliderSpec("Growl & Grit", 0.0...1.0, VoiceFXFormat.macroScale, help: VoiceFXHelp.macroGrit)
    static let macroSpace = VoiceFXSliderSpec("Cavern & Space", 0.0...1.0, VoiceFXFormat.macroScale, help: VoiceFXHelp.macroSpace)
    static let macroMix = VoiceFXSliderSpec("FX Wet/Dry Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.macroMix)

    // Pitch & Layering
    static let pitchSemitones = VoiceFXSliderSpec("Pitch", -12.0...12.0, VoiceFXFormat.semitones, help: VoiceFXHelp.pitchSemitones)
    static let formantShift = VoiceFXSliderSpec("Throat Formant", -12.0...12.0, VoiceFXFormat.semitones, help: VoiceFXHelp.formantShift)
    static let subOctave = VoiceFXSliderSpec("Sub-Octave -12 st", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.subOctave)
    static let harmonyShift = VoiceFXSliderSpec("Harmony Shift", -12.0...12.0, VoiceFXFormat.semitones, help: VoiceFXHelp.harmonySemitones)
    static let harmonyMix = VoiceFXSliderSpec("Harmony Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.harmonyMix)
    static let pitchDry = VoiceFXSliderSpec("Dry Voice Blend", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.pitchDry)

    // Dynamics
    static let gateThreshold = VoiceFXSliderSpec("Threshold", -70.0...(-15.0), VoiceFXFormat.decibelsInt, help: VoiceFXHelp.gateThreshold)
    static let gateRelease = VoiceFXSliderSpec("Release", 20.0...500.0, VoiceFXFormat.millisecondsInt, help: VoiceFXHelp.gateRelease)
    static let compThreshold = VoiceFXSliderSpec("Threshold", -40.0...0.0, VoiceFXFormat.decibelsInt, help: VoiceFXHelp.compressorThreshold)
    static let compRatio = VoiceFXSliderSpec("Ratio", 1.5...12.0, VoiceFXFormat.ratio, help: VoiceFXHelp.compressorRatio)
    static let compMakeup = VoiceFXSliderSpec("Makeup", 0.0...18.0, VoiceFXFormat.positiveDB, help: VoiceFXHelp.compressorMakeup)
    static let deEsserFreq = VoiceFXSliderSpec("Frequency", 4000.0...9000.0, VoiceFXFormat.hertzInt, help: VoiceFXHelp.deEsserFreq)
    static let deEsserThreshold = VoiceFXSliderSpec("Threshold", -45.0...(-6.0), VoiceFXFormat.decibelsInt, help: VoiceFXHelp.deEsserThreshold)
    static let deEsserMaxCut = VoiceFXSliderSpec("Max Cut", 0.0...15.0, VoiceFXFormat.decibelsTenths, help: VoiceFXHelp.deEsserMaxCut)

    // Texture
    static let driveAmount = VoiceFXSliderSpec("Drive", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.driveAmount)
    static let driveTone = VoiceFXSliderSpec("Dark / Bright Tone", -1.0...1.0, VoiceFXFormat.signedTone, help: VoiceFXHelp.driveTone)
    static let vocoderPitch = VoiceFXSliderSpec("Pitch", 55.0...330.0, VoiceFXFormat.hertzInt, help: VoiceFXHelp.vocoderPitch)
    static let vocoderMix = VoiceFXSliderSpec("Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.vocoderMix)
    static let ringModFreq = VoiceFXSliderSpec("Carrier", 20.0...800.0, VoiceFXFormat.hertzInt, help: VoiceFXHelp.ringModFreq)
    static let ringModMix = VoiceFXSliderSpec("Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.ringModMix)
    static let crusherBits = VoiceFXSliderSpec("Bit Depth", 4.0...16.0, VoiceFXFormat.bits, help: VoiceFXHelp.crusherBits)
    static let crusherDownsample = VoiceFXSliderSpec("Downsample", 1.0...16.0, VoiceFXFormat.downsample, help: VoiceFXHelp.crusherDownsample)
    static let crusherMix = VoiceFXSliderSpec("Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.crusherMix)
    static let chorusRate = VoiceFXSliderSpec("Rate", 0.1...5.0, VoiceFXFormat.hertzDecimal, help: VoiceFXHelp.chorusRate)
    static let chorusDepth = VoiceFXSliderSpec("Depth", 1.0...15.0, VoiceFXFormat.millisecondsTenths, help: VoiceFXHelp.chorusDepth)
    static let chorusMix = VoiceFXSliderSpec("Mix", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.chorusMix)

    // Space
    static let reverbDecay = VoiceFXSliderSpec("Decay", 0.1...0.95, VoiceFXFormat.percent, help: VoiceFXHelp.reverbDecay)
    static let reverbDamping = VoiceFXSliderSpec("Damping", 0.0...1.0, VoiceFXFormat.percent, help: VoiceFXHelp.reverbDamping)
    static let reverbMix = VoiceFXSliderSpec("Mix", 0.0...0.75, VoiceFXFormat.percent, help: VoiceFXHelp.reverbMix)
    static let delayTime = VoiceFXSliderSpec("Time", 15.0...600.0, VoiceFXFormat.millisecondsInt, help: VoiceFXHelp.delayTime)
    static let delayFeedback = VoiceFXSliderSpec("Feedback", 0.0...0.75, VoiceFXFormat.percent, help: VoiceFXHelp.delayFeedback)
    static let delayMix = VoiceFXSliderSpec("Mix", 0.0...0.65, VoiceFXFormat.percent, help: VoiceFXHelp.delayMix)
}
