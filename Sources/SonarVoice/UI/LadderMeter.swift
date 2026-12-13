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
        TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
            Canvas { context, size in
                let n = max(segmentCount, 4)
                let gap: CGFloat = 2
                let segmentHeight = max(2, (size.height - gap * CGFloat(n - 1)) / CGFloat(n))
                let lit = litCount(n: n)
                for i in 0..<n {
                    let y = size.height - CGFloat(i + 1) * segmentHeight - CGFloat(i) * gap
                    let rect = CGRect(x: 0, y: y, width: size.width, height: segmentHeight)
                    let isTop = i == n - 1
                    let on = isTop ? clipLatched : i < lit
                    let color = segmentColor(index: i, count: n, on: on, isClip: isTop && clipLatched)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color))
                }
            }
        }
        .accessibilityElement()
        .accessibilityValue(clipLatched
            ? "clipping, \(String(format: "%.1f", peakDBFS)) dBFS"
            : "\(String(format: "%.1f", peakDBFS)) dBFS")
    }

    private func litCount(n: Int) -> Int {
        let span = 0 - floorDBFS
        guard span > 0 else { return 0 }
        let frac = (min(max(peakDBFS, floorDBFS), 0) - floorDBFS) / span
        return min(n - 1, max(0, Int((frac * Float(n - 1)).rounded(.down))))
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
        return on ? lit : lit.opacity(0.14)
    }
}
