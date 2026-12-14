import XCTest
import SonarVoiceShared
@testable import SonarVoice

/// AppModel publishes the peaks and clip flags the menu-bar ladders read.
/// Requires macOS (Core Audio types on AppModel). The pure mapping lives in
/// `MenuBarMiniMeterTests`, which also runs on Linux.
@MainActor
final class MenuBarMeterBindingTests: XCTestCase {

    private var tempDirectory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var engine: MeterMockEngine!
    private var model: AppModel!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MenuBarMeterBindingTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "MenuBarMeterBindingTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        engine = MeterMockEngine()
        let store = try ProfileStore(directory: tempDirectory, defaults: defaults)
        model = AppModel(audioEngine: engine, profileManager: ProfileManager(store: store))
    }

    override func tearDownWithError() throws {
        model.menuBarMeterVisible = false
        model.metersVisible = false
        model.engineState = .idle
        try? FileManager.default.removeItem(at: tempDirectory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testMenuBarBindsPeaksToLitSegmentsWhileWindowMeterIsHidden() {
        model.engineState = .running
        XCTAssertFalse(model.metersVisible)
        engine.inputLinear = 0.1
        engine.outputLinear = 1

        XCTAssertEqual(model.inputPeakDBFS, -120)
        model.menuBarMeterVisible = true

        XCTAssertEqual(model.inputPeakDBFS, -20, accuracy: 0.02)
        XCTAssertEqual(model.outputPeakDBFS, 0, accuracy: 0.02)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: model.inputPeakDBFS), 7)
        XCTAssertEqual(MeterLadder.litCount(peakDBFS: model.outputPeakDBFS), 11)
        XCTAssertEqual(
            MeterLadder.segmentOpacity(on: MeterLadder.segmentIsOn(index: 0, peakDBFS: model.inputPeakDBFS, clipLatched: false)),
            1)
        let dark = MeterLadder.segmentCount - 2
        XCTAssertFalse(MeterLadder.segmentIsOn(index: dark, peakDBFS: model.inputPeakDBFS, clipLatched: false))
        XCTAssertEqual(MeterLadder.segmentOpacity(on: false), MeterLadder.ghostOpacity)
    }

    func testMenuBarClipLatchAndReset() {
        model.engineState = .running
        engine.inputLinear = 0.5
        engine.outputLinear = 0.5
        engine.inputClip = true
        engine.outputClip = true
        model.menuBarMeterVisible = true

        XCTAssertTrue(model.inputClipActive)
        XCTAssertTrue(model.outputClipActive)
        XCTAssertFalse(engine.inputClip)
        XCTAssertFalse(engine.outputClip)
        XCTAssertTrue(MeterLadder.segmentIsOn(
            index: MeterLadder.segmentCount - 1,
            peakDBFS: model.inputPeakDBFS,
            clipLatched: model.inputClipActive))

        model.clearInputClipIndicator()
        XCTAssertFalse(model.inputClipActive)
        XCTAssertTrue(model.outputClipActive)

        model.clearOutputClipIndicator()
        XCTAssertFalse(model.outputClipActive)
        XCTAssertFalse(MeterLadder.segmentIsOn(
            index: MeterLadder.segmentCount - 1,
            peakDBFS: model.outputPeakDBFS,
            clipLatched: model.outputClipActive))
    }
}

private final class MeterMockEngine: AudioEngineProtocol {
    var state: AudioEngineState = .idle
    var onStateChange: ((AudioEngineState) -> Void)?
    var virtualMicStatus: VirtualMicSinkStatus = .idle
    var onVirtualMicStatusChange: ((VirtualMicSinkStatus) -> Void)?
    var onSpectrum: (([Float], [Float]) -> Void)?
    var inputLinear: Float = 0
    var outputLinear: Float = 0
    var inputClip = false
    var outputClip = false

    func setSpectrumEnabled(_ enabled: Bool) {}
    func start() {}
    func stop() {}
    func setBypass(_ bypassed: Bool) {}
    func setPreamp(_ db: Double) {}
    func setOutputGain(_ db: Double) {}
    func setLimiterEnabled(_ enabled: Bool) {}
    func loadProfile(_ profile: EQProfile) {}
    func selectInputDevice(uid: String?) {}
    func setInputChannelMode(_ mode: InputChannelMode) {}
    func setVirtualMicChannelMode(_ mode: VirtualMicChannelMode) {}
    func latestInputPeakLinear() -> Float { inputLinear }
    func inputClipLatched() -> Bool { inputClip }
    func clearInputClipLatch() { inputClip = false }
    func latestOutputPeakLinear() -> Float { outputLinear }
    func outputClipLatched() -> Bool { outputClip }
    func clearOutputClipLatch() { outputClip = false }
    func inputActivity() -> AudioInputActivity {
        AudioInputActivity(renderCycles: 0, signalCycles: 0)
    }
}
