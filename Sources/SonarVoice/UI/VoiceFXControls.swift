import SwiftUI

struct VoiceFXCard<Content: View>: View {
    let title: String
    let iconName: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: iconName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

struct VoiceFXModuleSection<Content: View>: View {
    let controller: VoiceFXController
    let title: String
    let keyPath: WritableKeyPath<VoiceFXSettings, Bool>
    var badgeText: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Toggle(title, isOn: Binding(
                    get: { controller.settings[keyPath: keyPath] },
                    set: { val in controller.mutateSettings { $0[keyPath: keyPath] = val } }
                ))
                .font(.subheadline.weight(.medium))

                if let badgeText {
                    Spacer()
                    Text(badgeText)
                        .font(.system(.caption2, design: .monospaced).weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
            VStack(spacing: 5) { content() }
                .opacity(controller.settings[keyPath: keyPath] ? 1.0 : 0.55)
        }
    }
}

struct VoiceFXSettingSlider: View {
    let controller: VoiceFXController
    let label: String
    let keyPath: WritableKeyPath<VoiceFXSettings, Double>
    let range: ClosedRange<Double>
    let format: (Double) -> String

    init(
        _ controller: VoiceFXController,
        _ label: String,
        _ keyPath: WritableKeyPath<VoiceFXSettings, Double>,
        _ range: ClosedRange<Double>,
        _ format: @escaping (Double) -> String
    ) {
        self.controller = controller
        self.label = label
        self.keyPath = keyPath
        self.range = range
        self.format = format
    }

    var body: some View {
        VoiceFXSliderRow(
            label: label,
            value: controller.settings[keyPath: keyPath],
            range: range,
            format: format,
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
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    let onChange: (Double, Bool) -> Void

    @State private var draftValue: Double
    @State private var isDragging = false

    init(
        label: String,
        value: Double,
        range: ClosedRange<Double>,
        format: @escaping (Double) -> String,
        onChange: @escaping (Double, Bool) -> Void
    ) {
        self.label = label
        self.value = value
        self.range = range
        self.format = format
        self.onChange = onChange
        self._draftValue = State(initialValue: value)
    }

    var body: some View {
        let displayValue = isDragging ? draftValue : value
        HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 118, alignment: .leading)
            Slider(value: sliderBinding, in: range, onEditingChanged: handleEditingChanged)
                .controlSize(.small)
                .accessibilityLabel(label)
            Text(format(displayValue))
                .font(.caption.monospacedDigit())
                .frame(width: 62, alignment: .trailing)
        }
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
