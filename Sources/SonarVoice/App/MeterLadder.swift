import Foundation

/// Peak → ghost-LED ladder, and the main-actor sample step behind the meters.
/// `LadderMeter` draws this; nothing here runs on the audio thread.
enum MeterLadder {
    static let floorDBFS: Float = -60
    static let segmentCount = 12
    /// Main-actor poll (~20 Hz), same cadence as SonarForge's output meter.
    static let pollInterval: TimeInterval = 0.05
    /// Draw cap (30 fps), same floor as SonarForge's display-link frame interval.
    static let drawInterval: TimeInterval = 1.0 / 30.0
    static let clipHoldSeconds: TimeInterval = 2
    static let peakHoldDecayDB: Float = 0.75
    static let publishEpsilon: Float = 0.05
    /// Unlit segments stay drawn at this opacity.
    static let ghostOpacity: Double = 0.14

    struct Reading: Equatable {
        var peakDBFS: Float
        var holdDBFS: Float
        var clipActive: Bool
        var clipHoldUntil: Date?

        mutating func resetClip() {
            clipActive = false
            clipHoldUntil = nil
        }
    }

    static func shouldPoll(engineRunning: Bool, mainMetersVisible: Bool, menuBarMeterVisible: Bool) -> Bool {
        engineRunning && (mainMetersVisible || menuBarMeterVisible)
    }

    /// Level LEDs lit from the bottom. The top segment is the clip latch, so the
    /// level range maps onto `segmentCount - 1` steps.
    static func litCount(
        peakDBFS: Float,
        segmentCount: Int = segmentCount,
        floorDBFS: Float = floorDBFS
    ) -> Int {
        let n = max(segmentCount, 4)
        let span = 0 - floorDBFS
        guard span > 0 else { return 0 }
        let frac = (min(max(peakDBFS, floorDBFS), 0) - floorDBFS) / span
        return min(n - 1, max(0, Int((frac * Float(n - 1)).rounded(.down))))
    }

    static func segmentIsOn(
        index: Int,
        peakDBFS: Float,
        clipLatched: Bool,
        segmentCount: Int = segmentCount,
        floorDBFS: Float = floorDBFS
    ) -> Bool {
        let n = max(segmentCount, 4)
        if index == n - 1 { return clipLatched }
        return index >= 0 && index < litCount(peakDBFS: peakDBFS, segmentCount: n, floorDBFS: floorDBFS)
    }

    static func segmentOpacity(on: Bool) -> Double {
        on ? 1 : ghostOpacity
    }

    /// One polled sample. Returns true when the caller should clear the engine clip latch.
    static func ingest(
        reading: inout Reading,
        linearPeak: Float,
        engineLatched: Bool,
        now: Date
    ) -> Bool {
        let db: Float = linearPeak > 1e-9 ? 20 * log10(linearPeak) : floorDBFS
        let nextPeak = max(db, floorDBFS)
        if abs(nextPeak - reading.peakDBFS) > publishEpsilon
            || (nextPeak == floorDBFS && reading.peakDBFS != floorDBFS) {
            reading.peakDBFS = nextPeak
        }
        let currentHold = reading.holdDBFS
        let nextHold = max(currentHold - peakHoldDecayDB, nextPeak)
        if abs(nextHold - currentHold) > publishEpsilon
            || (nextHold == floorDBFS && currentHold != floorDBFS) {
            reading.holdDBFS = nextHold
        }
        var clearEngineLatch = false
        if engineLatched {
            reading.clipActive = true
            reading.clipHoldUntil = now.addingTimeInterval(clipHoldSeconds)
            clearEngineLatch = true
        }
        if let until = reading.clipHoldUntil, now >= until {
            reading.clipActive = false
            reading.clipHoldUntil = nil
        }
        return clearEngineLatch
    }
}
