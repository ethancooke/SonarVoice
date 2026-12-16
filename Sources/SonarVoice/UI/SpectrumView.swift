import SwiftUI

/// Live pre + post spectrum traces behind the EQ response curve.
/// TimelineView + Canvas at ~20 Hz of analyzer data polled from SpectrumFeed
/// (not bound as `@Observable` arrays on ContentView), automatically paused
/// whenever the engine is idle or the Parametric EQ tab is hidden.
struct SpectrumView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let isActive = appModel.isProcessing && appModel.selectedTab == .parametricEQ
        Group {
            if isActive {
                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { _ in
                    SpectrumCanvas(
                        feed: appModel.spectrumFeed,
                        generation: appModel.spectrumFeed.currentGeneration
                    )
                }
            } else {
                Color.clear
            }
        }
        .accessibilityLabel("Spectrum analyzer")
    }
}

private struct SpectrumCanvas: View {
    private struct TraceStyle {
        let strokeColor: Color
        let lineWidth: CGFloat
        let fillColor: Color?
    }

    let feed: SpectrumFeed
    /// Changing value property ensures SwiftUI invalidates and redraws the Canvas
    /// whenever `SpectrumFeed` publishes new FFT bins, while skipping redundant
    /// redraws when idle.
    let generation: UInt64

    var body: some View {
        Canvas { context, size in
            _ = generation
            feed.withLockedLevels { pre, post in
                draw(
                    pre,
                    in: &context,
                    size: size,
                    style: TraceStyle(
                        strokeColor: Color.secondary.opacity(0.55),
                        lineWidth: 1.25,
                        fillColor: nil
                    )
                )
                draw(
                    post,
                    in: &context,
                    size: size,
                    style: TraceStyle(
                        strokeColor: Color.accentColor.opacity(0.80),
                        lineWidth: 1.6,
                        fillColor: Color.accentColor.opacity(0.10)
                    )
                )
            }
        }
    }

    private func draw(
        _ bins: [Float],
        in context: inout GraphicsContext,
        size: CGSize,
        style: TraceStyle
    ) {
        guard bins.count > 1, size.width > 0, size.height > 0 else { return }
        let floor = SpectrumProcessor.floorDB
        var path = Path()
        let count = CGFloat(bins.count)
        var firstX: CGFloat = 0
        var lastX: CGFloat = size.width
        for i in bins.indices {
            // Each display bin covers 1/N of the log-frequency span; place its
            // point at the bin's geometric center so peaks align with the EQ grid.
            let x = (CGFloat(i) + 0.5) / count * size.width
            let frac = CGFloat((bins[i] - floor) / (0 - floor))
            let y = size.height - min(max(frac, 0), 1) * size.height
            if i == 0 {
                firstX = x
                path.move(to: CGPoint(x: x, y: y))
            } else {
                lastX = x
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        if let fillColor = style.fillColor {
            var fillPath = path
            fillPath.addLine(to: CGPoint(x: lastX, y: size.height))
            fillPath.addLine(to: CGPoint(x: firstX, y: size.height))
            fillPath.closeSubpath()
            context.fill(fillPath, with: .color(fillColor))
        }
        context.stroke(
            path,
            with: .color(style.strokeColor),
            style: StrokeStyle(lineWidth: style.lineWidth, lineCap: .round, lineJoin: .round)
        )
    }
}
