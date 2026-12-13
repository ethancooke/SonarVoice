import SwiftUI

/// Live pre + post spectrum traces behind the EQ response curve.
/// TimelineView + Canvas at ~20 Hz of analyzer data polled from SpectrumFeed
/// (not bound as `@Observable` arrays on ContentView).
struct SpectrumView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { _ in
            SpectrumCanvas(feed: appModel.spectrumFeed)
        }
        .accessibilityLabel("Spectrum analyzer")
    }
}

private struct SpectrumCanvas: View {
    let feed: SpectrumFeed

    var body: some View {
        Canvas { context, size in
            var pre: [Float] = []
            var post: [Float] = []
            _ = feed.copyPre(into: &pre)
            _ = feed.copyPost(into: &post)
            draw(pre, in: &context, size: size, color: Color.secondary.opacity(0.45))
            draw(post, in: &context, size: size, color: Color.accentColor.opacity(0.55))
        }
    }

    private func draw(_ bins: [Float], in context: inout GraphicsContext, size: CGSize, color: Color) {
        guard bins.count > 1, size.width > 0, size.height > 0 else { return }
        let floor = SpectrumProcessor.floorDB
        var path = Path()
        for i in bins.indices {
            let x = CGFloat(i) / CGFloat(bins.count - 1) * size.width
            let frac = CGFloat((bins[i] - floor) / (0 - floor))
            let y = size.height - min(max(frac, 0), 1) * size.height
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(path, with: .color(color), lineWidth: 1.2)
    }
}
