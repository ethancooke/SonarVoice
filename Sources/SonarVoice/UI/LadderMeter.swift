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
