import SwiftUI

/// Audio-interface-style segmented LED ladder (green → amber → red).
/// Unlit segments stay faintly visible as ghost LEDs. The top red LED is the
/// sticky clip latch. Drawn with Canvas + TimelineView at ~30 fps so slider
/// tracking does not stall it via `@Observable` body churn alone — peak
/// values still come from AppModel, so the meter is a leaf view.
struct LadderMeter: View {
    var peakDBFS: Float
    var holdDBFS: Float
    var clipLatched: Bool
    var floorDBFS: Float = AppModel.outputMeterFloorDBFS
    var segmentCount: Int = 12

    var body: some View {
        TimelineView(.periodic(from: .now, by: MeterLadder.drawInterval)) { _ in
            Canvas { context, size in
                let n = max(segmentCount, 4)
                let gap: CGFloat = 2
                let segmentHeight = max(2, (size.height - gap * CGFloat(n - 1)) / CGFloat(n))
                for i in 0..<n {
                    let y = size.height - CGFloat(i + 1) * segmentHeight - CGFloat(i) * gap
                    let rect = CGRect(x: 0, y: y, width: size.width, height: segmentHeight)
                    let on = MeterLadder.segmentIsOn(
                        index: i,
                        peakDBFS: peakDBFS,
                        clipLatched: clipLatched,
                        segmentCount: n,
                        floorDBFS: floorDBFS)
                    let color = segmentColor(index: i, count: n, on: on, isClip: i == n - 1 && clipLatched)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
                }
            }
        }
        .accessibilityElement()
        .accessibilityValue(clipLatched
            ? "clipping, \(String(format: "%.1f", peakDBFS)) dBFS"
            : "\(String(format: "%.1f", peakDBFS)) dBFS")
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
