import XCTest
@testable import SonarVoice

/// Observable meter bindings: dBFS peak → lit ladder segments, and clip latch / reset.
/// Segment drawing is SwiftUI and is covered on macOS only.
final class MenuBarMiniMeterTests: XCTestCase {

    private let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

    func testPeakBindsToLitSegments() {
        var reading = MeterLadder.Reading(peakDBFS: -120, holdDBFS: -120, clipActive: false, clipHoldUntil: nil)
        XCTAssertFalse(MeterLadder.ingest(reading: &reading, linearPeak: 0.1, engineLatched: false, now: t0))
        XCTAssertEqual(reading.peakDBFS, -20, accuracy: 0.02)

        let lit = MeterLadder.litCount(peakDBFS: reading.peakDBFS)
        XCTAssertEqual(lit, 7)
        XCTAssertEqual(lit, MeterLadder.litCount(peakDBFS: -20))

        let n = MeterLadder.segmentCount
        for index in 0..<lit {
            XCTAssertTrue(MeterLadder.segmentIsOn(index: index, peakDBFS: reading.peakDBFS, clipLatched: false))
        }
        for index in lit..<(n - 1) {
            XCTAssertFalse(MeterLadder.segmentIsOn(index: index, peakDBFS: reading.peakDBFS, clipLatched: false))
            XCTAssertEqual(MeterLadder.segmentOpacity(on: false), MeterLadder.ghostOpacity)
        }
        XCTAssertFalse(MeterLadder.segmentIsOn(index: n - 1, peakDBFS: reading.peakDBFS, clipLatched: false))
    }

    func testLitCountTracksPeakAcrossTheLadder() {
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: -120), 0)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: MeterLadder.floorDBFS), 0)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: -30), 5)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: 0), 11)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: 6), 11)

        let steps = Float(MeterLadder.segmentCount - 1)
        let span = 0 - MeterLadder.floorDBFS
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: MeterLadder.floorDBFS + span * (1.2 / steps)), 1)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: MeterLadder.floorDBFS + span * (5.2 / steps)), 5)
    }

    func testFullScaleLightsLevelSegmentsAndLeavesClipDark() {
        let n = MeterLadder.segmentCount
        for index in 0..<(n - 1) {
            XCTAssertTrue(MeterLadder.segmentIsOn(index: index, peakDBFS: 0, clipLatched: false))
        }
        XCTAssertFalse(MeterLadder.segmentIsOn(index: n - 1, peakDBFS: 0, clipLatched: false))
        XCTAssertEqual(MeterLadder.segmentOpacity(on: true), 1)
        XCTAssertEqual(MeterLadder.ghostOpacity, 0.14, accuracy: 0.0001)
        XCTAssertGreaterThan(MeterLadder.ghostOpacity, 0)
    }

    func testSilenceWithClipLightsOnlyTheTopSegment() {
        let n = MeterLadder.segmentCount
        for index in 0..<(n - 1) {
            XCTAssertFalse(MeterLadder.segmentIsOn(index: index, peakDBFS: -60, clipLatched: true))
        }
        XCTAssertTrue(MeterLadder.segmentIsOn(index: n - 1, peakDBFS: -60, clipLatched: true))
    }

    func testClipLatchHoldsUntilReset() {
        var reading = MeterLadder.Reading(
            peakDBFS: MeterLadder.floorDBFS,
            holdDBFS: MeterLadder.floorDBFS,
            clipActive: false,
            clipHoldUntil: nil)

        XCTAssertTrue(MeterLadder.ingest(reading: &reading, linearPeak: 0.5, engineLatched: true, now: t0))
        XCTAssertTrue(reading.clipActive)
        XCTAssertEqual(reading.clipHoldUntil, Optional(t0.addingTimeInterval(MeterLadder.clipHoldSeconds)))

        let mid = t0.addingTimeInterval(MeterLadder.clipHoldSeconds - 0.1)
        XCTAssertFalse(MeterLadder.ingest(reading: &reading, linearPeak: 0.5, engineLatched: false, now: mid))
        XCTAssertTrue(reading.clipActive)

        reading.resetClip()
        XCTAssertFalse(reading.clipActive)
        XCTAssertNil(reading.clipHoldUntil)

        let afterReset = mid.addingTimeInterval(0.05)
        XCTAssertFalse(MeterLadder.ingest(reading: &reading, linearPeak: 0.5, engineLatched: false, now: afterReset))
        XCTAssertFalse(reading.clipActive)

        XCTAssertTrue(MeterLadder.ingest(reading: &reading, linearPeak: 1, engineLatched: true, now: afterReset))
        XCTAssertTrue(reading.clipActive)
    }

    func testClipHoldExpiresAndRelatchExtendsIt() {
        var reading = MeterLadder.Reading(
            peakDBFS: MeterLadder.floorDBFS,
            holdDBFS: MeterLadder.floorDBFS,
            clipActive: false,
            clipHoldUntil: nil)
        XCTAssertTrue(MeterLadder.ingest(reading: &reading, linearPeak: 1, engineLatched: true, now: t0))

        let end = t0.addingTimeInterval(MeterLadder.clipHoldSeconds)
        XCTAssertFalse(MeterLadder.ingest(reading: &reading, linearPeak: 0.2, engineLatched: false, now: end))
        XCTAssertFalse(reading.clipActive)
        XCTAssertNil(reading.clipHoldUntil)

        XCTAssertTrue(MeterLadder.ingest(reading: &reading, linearPeak: 1, engineLatched: true, now: end))
        XCTAssertTrue(reading.clipActive)
        let extended = end.addingTimeInterval(MeterLadder.clipHoldSeconds - 0.01)
        XCTAssertFalse(MeterLadder.ingest(reading: &reading, linearPeak: 1, engineLatched: false, now: extended))
        XCTAssertTrue(reading.clipActive, "a new latch starts a fresh hold")
    }

    func testMenuBarPollsWhenTheMainWindowMeterIsHidden() {
        XCTAssertTrue(MeterLadder.shouldPoll(engineRunning: true, mainMetersVisible: false, menuBarMeterVisible: true))
        XCTAssertFalse(MeterLadder.shouldPoll(engineRunning: true, mainMetersVisible: false, menuBarMeterVisible: false))
        XCTAssertTrue(MeterLadder.shouldPoll(engineRunning: true, mainMetersVisible: true, menuBarMeterVisible: false))
        XCTAssertFalse(MeterLadder.shouldPoll(engineRunning: false, mainMetersVisible: true, menuBarMeterVisible: true))
        XCTAssertEqual(1.0 / MeterLadder.pollInterval, 20, accuracy: 0.001)
        XCTAssertEqual(1.0 / MeterLadder.drawInterval, 30, accuracy: 0.001)
    }
}
