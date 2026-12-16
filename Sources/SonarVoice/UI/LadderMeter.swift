import AppKit
import SwiftUI

/// Wraps a high-frequency `TimelineView` + `Canvas` leaf inside its own
/// `NSHostingView` with `sizingOptions = []` so periodic frame ticks redraw
/// only the leaf canvas without invalidating the parent `NSWindow` layout tree.
struct IsolatedTimelineHost<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ nsView: NSHostingView<Content>, context: Context) {
        nsView.rootView = content
    }
}

/// Lightweight AppKit capsule pill for live numeric telemetry (Pitch / GR dB).
/// Polls a non-`@Observable` closure on a low-rate timer only while active and
/// attached to a window, updating `NSTextField.stringValue` directly without
/// touching SwiftUI's `AttributeGraph` or triggering `NSWindow.layoutIfNeeded()`.
struct LiveMonospacedPill: NSViewRepresentable {
    let isActive: Bool
    let readText: () -> String

    func makeNSView(context: Context) -> LiveMonospacedPillView {
        LiveMonospacedPillView(isActive: isActive, readText: readText)
    }

    func updateNSView(_ nsView: LiveMonospacedPillView, context: Context) {
        nsView.configure(isActive: isActive, readText: readText)
    }
}

final class LiveMonospacedPillView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var isActive: Bool
    private var readText: () -> String
    private var timer: Timer?
    private var lastText: String = ""

    init(isActive: Bool, readText: @escaping () -> String) {
        self.isActive = isActive
        self.readText = readText
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        label.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.drawsBackground = false
        label.isBordered = false
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)
        updateBackgroundColor()
        refreshNow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        timer?.invalidate()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let textHeight = label.intrinsicContentSize.height
        let yOffset = floor((bounds.height - textHeight) / 2)
        label.frame = CGRect(x: 4, y: yOffset, width: max(0, bounds.width - 8), height: textHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackgroundColor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncTimer()
    }

    func configure(isActive: Bool, readText: @escaping () -> String) {
        self.isActive = isActive
        self.readText = readText
        refreshNow()
        syncTimer()
    }

    private func updateBackgroundColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
    }

    private func syncTimer() {
        let shouldRun = isActive && window != nil
        if shouldRun && timer == nil {
            let next = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in
                self?.refreshNow()
            }
            next.tolerance = 0.03
            RunLoop.main.add(next, forMode: .default)
            timer = next
        } else if !shouldRun, let existing = timer {
            existing.invalidate()
            timer = nil
            refreshNow()
        }
    }

    private func refreshNow() {
        let next = readText()
        guard next != lastText else { return }
        lastText = next
        label.stringValue = next
    }
}

/// Audio-interface-style segmented LED ladder (green → amber → red).
/// Unlit segments stay faintly visible as ghost LEDs. The top red LED is the
/// sticky clip latch.
///
/// Performance: `LiveLadderMeter` polls a non-`@Observable` closure from
/// `TimelineView` (~30 fps, paused when inactive) inside an isolated
/// `NSHostingView`, passing only the discrete `litCount` (`0...segmentCount-1`)
/// and `clipLatched` flag into an `.equatable()` `Canvas` leaf.
struct LiveLadderMeter: View {
    let isActive: Bool
    let readPeakDBFS: () -> Float
    let clipLatched: Bool
    var floorDBFS: Float = AppModel.outputMeterFloorDBFS
    var segmentCount: Int = MeterLadder.segmentCount

    var body: some View {
        IsolatedTimelineHost(
            content: LiveLadderMeterLeaf(
                isActive: isActive,
                readPeakDBFS: readPeakDBFS,
                clipLatched: clipLatched,
                floorDBFS: floorDBFS,
                segmentCount: segmentCount
            )
        )
        .accessibilityElement()
        .accessibilityValue(clipLatched ? "clipping" : "level meter")
    }
}

private struct LiveLadderMeterLeaf: View {
    private static let alignedEpoch = Date(timeIntervalSinceReferenceDate: 0)

    let isActive: Bool
    let readPeakDBFS: () -> Float
    let clipLatched: Bool
    let floorDBFS: Float
    let segmentCount: Int

    var body: some View {
        if isActive {
            TimelineView(.periodic(from: Self.alignedEpoch, by: MeterLadder.drawInterval)) { _ in
                let lit = MeterLadder.litCount(
                    peakDBFS: readPeakDBFS(),
                    segmentCount: segmentCount,
                    floorDBFS: floorDBFS
                )
                LadderMeterCanvas(
                    litCount: lit,
                    clipLatched: clipLatched,
                    segmentCount: segmentCount
                )
                .equatable()
            }
        } else {
            LadderMeterCanvas(
                litCount: 0,
                clipLatched: clipLatched,
                segmentCount: segmentCount
            )
            .equatable()
        }
    }
}

/// Static-value wrapper retained for previews / tests.
struct LadderMeter: View {
    var peakDBFS: Float
    var holdDBFS: Float
    var clipLatched: Bool
    var floorDBFS: Float = AppModel.outputMeterFloorDBFS
    var segmentCount: Int = MeterLadder.segmentCount

    var body: some View {
        let lit = MeterLadder.litCount(
            peakDBFS: peakDBFS,
            segmentCount: segmentCount,
            floorDBFS: floorDBFS
        )
        LadderMeterCanvas(
            litCount: lit,
            clipLatched: clipLatched,
            segmentCount: segmentCount
        )
        .accessibilityElement()
        .accessibilityValue(clipLatched
            ? "clipping, \(String(format: "%.1f", peakDBFS)) dBFS"
            : "\(String(format: "%.1f", peakDBFS)) dBFS")
    }
}

private struct LadderMeterCanvas: View, Equatable {
    let litCount: Int
    let clipLatched: Bool
    let segmentCount: Int

    var body: some View {
        Canvas { context, size in
            let n = max(segmentCount, 4)
            let gap: CGFloat = 2
            let segmentHeight = max(2, (size.height - gap * CGFloat(n - 1)) / CGFloat(n))
            for i in 0..<n {
                let y = size.height - CGFloat(i + 1) * segmentHeight - CGFloat(i) * gap
                let rect = CGRect(x: 0, y: y, width: size.width, height: segmentHeight)
                let isClipSlot = i == n - 1
                let on = isClipSlot ? clipLatched : (i < litCount)
                let color = segmentColor(index: i, count: n, on: on, isClip: isClipSlot && clipLatched)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
            }
        }
    }

    private func segmentColor(index: Int, count: Int, on: Bool, isClip: Bool) -> Color {
        let t = Double(index) / Double(max(count - 1, 1))
        let lit: Color
        if isClip {
            lit = .red
        } else if t < 0.62 {
            lit = Color(red: 0.25, green: 0.85, blue: 0.35)
        } else if t < 0.85 {
            lit = Color(red: 0.95, green: 0.72, blue: 0.12)
        } else {
            lit = Color(red: 0.95, green: 0.18, blue: 0.16)
        }
        return on ? lit : lit.opacity(MeterLadder.segmentOpacity(on: false))
    }
}
