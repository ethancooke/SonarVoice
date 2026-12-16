import XCTest
#if canImport(SonarVoiceShared)
import SonarVoiceShared
#endif
@testable import SonarVoice

final class InputChannelSelectorTests: XCTestCase {

    func testChannel1CopiesLeft() {
        let source: [Float32] = [0.5, -0.25, 0.8, -0.1]
        var dest = [Float32](repeating: 0, count: 2)
        source.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                InputChannelSelector.mix(
                    source: src.baseAddress!, frameCount: 2, channelCount: 2,
                    mode: .channel1, destination: dst.baseAddress!)
            }
        }
        XCTAssertEqual(dest[0], 0.5)
        XCTAssertEqual(dest[1], 0.8)
    }

    func testChannel2CopiesRight() {
        let source: [Float32] = [0.5, -0.25, 0.8, -0.1]
        var dest = [Float32](repeating: 0, count: 2)
        source.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                InputChannelSelector.mix(
                    source: src.baseAddress!, frameCount: 2, channelCount: 2,
                    mode: .channel2, destination: dst.baseAddress!)
            }
        }
        XCTAssertEqual(dest[0], -0.25)
        XCTAssertEqual(dest[1], -0.1)
    }

    func testSumAveragesLeftAndRight() {
        let source: [Float32] = [1, 0.5, 0.2, 0.4]
        var dest = [Float32](repeating: 0, count: 2)
        source.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                InputChannelSelector.mix(
                    source: src.baseAddress!, frameCount: 2, channelCount: 2,
                    mode: .sum, destination: dst.baseAddress!)
            }
        }
        XCTAssertEqual(dest[0], 0.75, accuracy: 1e-6)
        XCTAssertEqual(dest[1], 0.3, accuracy: 1e-6)
    }

    func testPlanarBuffersFeedChannel2AndSum() {
        let left: [Float32] = [0.5, 0.8]
        let right: [Float32] = [-0.25, -0.1]
        var dest = [Float32](repeating: 0, count: 2)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                dest.withUnsafeMutableBufferPointer { dst in
                    InputChannelSelector.mixStrided(
                        channel0: CapturedChannel(samples: l.baseAddress!, stride: 1),
                        channel1: CapturedChannel(samples: r.baseAddress!, stride: 1),
                        frameCount: 2, mode: .channel2, destination: dst.baseAddress!)
                }
            }
        }
        XCTAssertEqual(dest[0], -0.25)
        XCTAssertEqual(dest[1], -0.1)

        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                dest.withUnsafeMutableBufferPointer { dst in
                    InputChannelSelector.mixStrided(
                        channel0: CapturedChannel(samples: l.baseAddress!, stride: 1),
                        channel1: CapturedChannel(samples: r.baseAddress!, stride: 1),
                        frameCount: 2, mode: .sum, destination: dst.baseAddress!)
                }
            }
        }
        XCTAssertEqual(dest[0], 0.125, accuracy: 1e-6)
        XCTAssertEqual(dest[1], 0.35, accuracy: 1e-6)
    }

    func testMonoDeviceFallsBackForChannel2AndSum() {
        let source: [Float32] = [0.4, 0.6]
        var dest = [Float32](repeating: -1, count: 2)
        source.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                InputChannelSelector.mix(
                    source: src.baseAddress!, frameCount: 2, channelCount: 1,
                    mode: .channel2, destination: dst.baseAddress!)
            }
        }
        XCTAssertEqual(dest, [0.4, 0.6])
        source.withUnsafeBufferPointer { src in
            dest.withUnsafeMutableBufferPointer { dst in
                InputChannelSelector.mix(
                    source: src.baseAddress!, frameCount: 2, channelCount: 1,
                    mode: .sum, destination: dst.baseAddress!)
            }
        }
        XCTAssertEqual(dest, [0.4, 0.6])
    }
}

final class AutoPreampTests: XCTestCase {

    func testAutoPreampCancelsLargestPositiveBoost() {
        let bands = [
            EQBand(type: .peaking, frequency: 1000, gain: 6, q: 1),
            EQBand(type: .peaking, frequency: 200, gain: -3, q: 1),
            EQBand(type: .highPass, frequency: 80, gain: 12, q: 0.7),
        ]
        XCTAssertEqual(GainMath.autoPreampDB(for: bands), -6, accuracy: 1e-9)
    }

    func testAutoPreampZeroWhenNoBoosts() {
        let bands = [
            EQBand(type: .peaking, frequency: 1000, gain: -4, q: 1),
            EQBand(type: .highPass, frequency: 80, gain: 0, q: 0.7),
        ]
        XCTAssertEqual(GainMath.autoPreampDB(for: bands), 0, accuracy: 1e-9)
    }

    func testFactoryPresetsShipWithAutoPreamp() {
        for preset in EQProfile.factoryPresets {
            XCTAssertEqual(preset.preamp, GainMath.autoPreampDB(for: preset.bands), accuracy: 1e-9,
                           "\(preset.name) preamp must cancel its largest boost")
        }
    }
}

final class SafetyLimiterTests: XCTestCase {

    func testCeilingClipsOversAndPassesQuietSamples() {
        let ceiling: Float = 0.99
        XCTAssertEqual(SafetyLimiter.clip(0.5, ceiling: ceiling), 0.5)
        XCTAssertEqual(SafetyLimiter.clip(1.2, ceiling: ceiling), ceiling)
        XCTAssertEqual(SafetyLimiter.clip(-1.5, ceiling: ceiling), -ceiling)
        XCTAssertEqual(SafetyLimiter.clip(0.99, ceiling: ceiling), ceiling)
    }

    func testProcessInPlaceWhenEnabled() {
        let limiter = SafetyLimiter()
        limiter.setEnabled(true)
        limiter.setCeiling(0.8)
        var buffer: [Float32] = [0.2, 1.0, -0.9]
        buffer.withUnsafeMutableBufferPointer { ptr in
            limiter.process(ptr.baseAddress!, count: 3)
        }
        XCTAssertEqual(buffer[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(buffer[1], 0.8, accuracy: 1e-6)
        XCTAssertEqual(buffer[2], -0.8, accuracy: 1e-6)
    }

    func testDisabledIsBitExact() {
        let limiter = SafetyLimiter()
        limiter.setEnabled(false)
        var buffer: [Float32] = [1.5, -2]
        let original = buffer
        buffer.withUnsafeMutableBufferPointer { ptr in
            limiter.process(ptr.baseAddress!, count: 2)
        }
        XCTAssertEqual(buffer, original)
    }
}

#if os(macOS)
final class MicBindingStoreTests: XCTestCase {

    func testBindAndRecallByDeviceUID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try MicBindingStore(directory: dir)
        let profileID = UUID()
        var map: [String: MicBinding] = [:]
        map["uid-scarlett"] = MicBinding(deviceUID: "uid-scarlett", profileID: profileID, channelMode: .channel1)
        try store.save(map)

        let loaded = store.loadAll()
        let binding = try XCTUnwrap(loaded["uid-scarlett"])
        XCTAssertEqual(binding.profileID, profileID)
        XCTAssertEqual(binding.channelMode, .channel1)
        XCTAssertNil(loaded["other"])
    }

    func testChannelModePersistsWithBinding() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try MicBindingStore(directory: dir)
        try store.save([
            "bt": MicBinding(deviceUID: "bt", profileID: FactoryPresetID.headsetBluetooth, channelMode: .sum)
        ])
        XCTAssertEqual(store.loadAll()["bt"]?.channelMode, .sum)
        XCTAssertEqual(store.loadAll()["bt"]?.profileID, FactoryPresetID.headsetBluetooth)
    }
}
#endif

final class FactoryPresetLoadingTests: XCTestCase {

    func testShippedPresetCatalog() {
        let names = EQProfile.factoryPresets.map(\.name)
        XCTAssertEqual(names, [
            "Flat",
            "Dynamic/Broadcast Mic",
            "Condenser De-Harsh",
            "Built-in Laptop Mic Cleanup",
            "Headset/Bluetooth Clarity",
            "Rumble & Plosive Cut",
        ])
        XCTAssertEqual(Set(EQProfile.factoryPresets.map(\.id)).count, 6)
        XCTAssertEqual(EQProfile.flat.id, FactoryPresetID.flat)
        XCTAssertTrue(EQProfile.factoryPresets.allSatisfy(\.isFactory))
    }
}

#if os(macOS)
@MainActor
final class MicBindingRecallTests: XCTestCase {

    func testSelectingDeviceRecallsBoundProfileAndChannel() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "com.sonarvoice.tests.bind.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }

        let store = try ProfileStore(directory: dir, defaults: defaults)
        let manager = ProfileManager(store: store)
        let user = manager.create(name: "Scarlett Mic")
        let bindings = try MicBindingStore(directory: dir)
        try bindings.save([
            "uid-scarlett": MicBinding(
                deviceUID: "uid-scarlett",
                profileID: user.id,
                channelMode: .channel2)
        ])

        let devices = FakeInputDevices()
        devices.devices = [
            AudioInputDevice(id: 1, uid: "uid-default", name: "Built-in", inputChannelCount: 1),
            AudioInputDevice(id: 2, uid: "uid-scarlett", name: "Scarlett", inputChannelCount: 2),
        ]
        devices.defaultUID = "uid-default"
        let model = AppModel(
            audioEngine: BindingMockEngine(),
            profileManager: manager,
            micBindingStore: bindings,
            deviceCatalog: devices.catalog())
        model.manualProfileOverride = false
        model.selectedInputUID = "uid-scarlett"

        XCTAssertEqual(model.inputChannelMode, .channel2)
        XCTAssertEqual(model.currentProfile.id, user.id)
        XCTAssertEqual(model.currentProfile.name, "Scarlett Mic")
    }
}

private final class BindingMockEngine: AudioEngineProtocol {
    var state: AudioEngineState = .idle
    var onStateChange: ((AudioEngineState) -> Void)?
    var virtualMicStatus: VirtualMicSinkStatus = .idle
    var onVirtualMicStatusChange: ((VirtualMicSinkStatus) -> Void)?
    var onSpectrum: (([Float], [Float]) -> Void)?
    private(set) var selectedUIDs: [String?] = []
    func setSpectrumEnabled(_ enabled: Bool) {}
    func start() {}
    func stop() {}
    func setBypass(_ bypassed: Bool) {}
    func setPreamp(_ db: Double) {}
    func setOutputGain(_ db: Double) {}
    func setLimiterEnabled(_ enabled: Bool) {}
    func loadProfile(_ profile: EQProfile) {}
    func selectInputDevice(uid: String?) { selectedUIDs.append(uid) }
    func setInputChannelMode(_ mode: InputChannelMode) {}
    func setVirtualMicChannelMode(_ mode: VirtualMicChannelMode) {}
    func latestInputPeakLinear() -> Float { 0 }
    func inputClipLatched() -> Bool { false }
    func clearInputClipLatch() {}
    func latestOutputPeakLinear() -> Float { 0 }
    func outputClipLatched() -> Bool { false }
    func clearOutputClipLatch() {}
    func inputActivity() -> AudioInputActivity { AudioInputActivity(renderCycles: 0, signalCycles: 0) }
}

/// Device-list and default-input callbacks drive binding recall. Unplugging a
/// real interface is Mac-only; these tests use a fake device list.
@MainActor
final class CapturedInputBindingTests: XCTestCase {

    @MainActor
    private struct Fixture {
        let directory: URL
        let suite: String
        let defaults: UserDefaults
        let store: MicBindingStore
        let manager: ProfileManager
        let devices: FakeInputDevices
        let engine: BindingMockEngine
        let scarlettProfile: EQProfile
        let laptopProfile: EQProfile

        func makeModel() -> AppModel {
            AppModel(
                audioEngine: engine,
                profileManager: manager,
                micBindingStore: store,
                deviceCatalog: devices.catalog())
        }

        func cleanup() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private func makeFixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "com.sonarvoice.tests.capture.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let profileStore = try ProfileStore(directory: directory, defaults: defaults)
        let manager = ProfileManager(store: profileStore)
        let scarlettProfile = manager.create(name: "Scarlett Mic")
        let laptopProfile = manager.create(name: "Laptop Mic")
        let store = try MicBindingStore(directory: directory)
        try store.save([
            "uid-scarlett": MicBinding(
                deviceUID: "uid-scarlett", profileID: scarlettProfile.id, channelMode: .channel2),
            "uid-laptop": MicBinding(
                deviceUID: "uid-laptop", profileID: laptopProfile.id, channelMode: .sum),
        ])
        let devices = FakeInputDevices()
        devices.devices = [Self.mic(2, "uid-scarlett", "Scarlett"), Self.mic(3, "uid-laptop", "Laptop")]
        devices.defaultUID = "uid-scarlett"
        return Fixture(
            directory: directory,
            suite: suite,
            defaults: defaults,
            store: store,
            manager: manager,
            devices: devices,
            engine: BindingMockEngine(),
            scarlettProfile: scarlettProfile,
            laptopProfile: laptopProfile)
    }

    private static func mic(_ id: UInt32, _ uid: String, _ name: String) -> AudioInputDevice {
        AudioInputDevice(id: id, uid: uid, name: name, inputChannelCount: 2)
    }

    func testSystemDefaultChangeLoadsThatDevicesBinding() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()
        XCTAssertEqual(model.currentInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentProfile.id, fixture.scarlettProfile.id)
        XCTAssertEqual(model.inputChannelMode, .channel2)
        XCTAssertNil(model.selectedInputUID)
        XCTAssertTrue(fixture.engine.selectedUIDs.isEmpty)

        fixture.devices.devices.append(Self.mic(4, "uid-extra", "Extra"))
        fixture.devices.emitDeviceListChange()
        XCTAssertEqual(model.currentProfile.id, fixture.scarlettProfile.id)
        XCTAssertTrue(fixture.engine.selectedUIDs.isEmpty)

        fixture.devices.defaultUID = "uid-laptop"
        fixture.devices.emitDefaultInputChange()
        XCTAssertEqual(model.currentInputUID, "uid-laptop")
        XCTAssertEqual(model.currentProfile.id, fixture.laptopProfile.id)
        XCTAssertEqual(model.inputChannelMode, .sum)
        XCTAssertNil(model.selectedInputUID)
        XCTAssertTrue(fixture.engine.selectedUIDs.isEmpty)
    }

    func testSystemDefaultUnplugFollowsTheNewDefault() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()

        fixture.devices.devices = [Self.mic(3, "uid-laptop", "Laptop")]
        fixture.devices.defaultUID = "uid-laptop"
        fixture.devices.emitDeviceListChange()
        fixture.devices.emitDefaultInputChange()
        XCTAssertNil(model.selectedInputUID)
        XCTAssertEqual(model.currentInputUID, "uid-laptop")
        XCTAssertEqual(model.currentProfile.id, fixture.laptopProfile.id)
        XCTAssertTrue(fixture.engine.selectedUIDs.isEmpty)

        fixture.devices.devices = [
            Self.mic(3, "uid-laptop", "Laptop"),
            Self.mic(2, "uid-scarlett", "Scarlett"),
        ]
        fixture.devices.emitDeviceListChange()
        XCTAssertNil(model.selectedInputUID)
        XCTAssertEqual(model.currentInputUID, "uid-laptop")
        XCTAssertEqual(model.currentProfile.id, fixture.laptopProfile.id)
        XCTAssertTrue(fixture.engine.selectedUIDs.isEmpty)
    }

    func testExplicitPickIgnoresDefaultInputChange() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()
        model.selectedInputUID = "uid-scarlett"
        XCTAssertEqual(fixture.engine.selectedUIDs, ["uid-scarlett"])

        fixture.devices.defaultUID = "uid-laptop"
        fixture.devices.emitDefaultInputChange()
        XCTAssertEqual(model.selectedInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentProfile.id, fixture.scarlettProfile.id)
        XCTAssertEqual(fixture.engine.selectedUIDs, ["uid-scarlett"])
    }

    func testUnplugClearsDeadUIDAndReplugRecapturesExplicitPick() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()
        model.selectedInputUID = "uid-scarlett"

        fixture.devices.devices = [Self.mic(3, "uid-laptop", "Laptop")]
        fixture.devices.defaultUID = "uid-laptop"
        fixture.devices.emitDeviceListChange()
        fixture.devices.emitDefaultInputChange()

        XCTAssertNil(model.selectedInputUID)
        XCTAssertEqual(model.currentInputUID, "uid-laptop")
        XCTAssertEqual(model.currentProfile.id, fixture.laptopProfile.id)
        XCTAssertEqual(model.inputChannelMode, .sum)
        XCTAssertEqual(fixture.engine.selectedUIDs, ["uid-scarlett", nil])

        model.inputChannelMode = .channel1
        let saved = fixture.store.loadAll()
        XCTAssertEqual(saved["uid-laptop"]?.channelMode, .channel1)
        XCTAssertEqual(saved["uid-laptop"]?.profileID, fixture.laptopProfile.id)
        XCTAssertEqual(saved["uid-scarlett"]?.channelMode, .channel2)
        XCTAssertEqual(saved["uid-scarlett"]?.profileID, fixture.scarlettProfile.id)
        XCTAssertNil(model.micBindingSaveError)

        fixture.devices.devices = [
            Self.mic(3, "uid-laptop", "Laptop"),
            Self.mic(2, "uid-scarlett", "Scarlett"),
        ]
        fixture.devices.emitDeviceListChange()
        XCTAssertEqual(model.selectedInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentProfile.id, fixture.scarlettProfile.id)
        XCTAssertEqual(model.inputChannelMode, .channel2)
        XCTAssertEqual(fixture.engine.selectedUIDs, ["uid-scarlett", nil, "uid-scarlett"])
    }

    func testChoosingSystemDefaultWhileUnpluggedDoesNotRecapture() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()
        model.selectedInputUID = "uid-scarlett"
        fixture.devices.devices = [Self.mic(3, "uid-laptop", "Laptop")]
        fixture.devices.defaultUID = "uid-laptop"
        fixture.devices.emitDeviceListChange()
        XCTAssertNil(model.selectedInputUID)

        model.selectedInputUID = nil
        fixture.devices.devices = [
            Self.mic(3, "uid-laptop", "Laptop"),
            Self.mic(2, "uid-scarlett", "Scarlett"),
        ]
        fixture.devices.emitDeviceListChange()
        XCTAssertNil(model.selectedInputUID)
        XCTAssertEqual(model.currentInputUID, "uid-laptop")
        XCTAssertEqual(model.currentProfile.id, fixture.laptopProfile.id)
        XCTAssertEqual(fixture.engine.selectedUIDs, ["uid-scarlett", nil])
    }

    func testBindingSaveFailureIsVisible() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let model = fixture.makeModel()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.directory.path)
        model.inputChannelMode = .channel1
        let error = try XCTUnwrap(model.micBindingSaveError)
        XCTAssertTrue(error.hasPrefix("Couldn’t save the mic binding"))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.directory.path)
        model.inputChannelMode = .sum
        XCTAssertNil(model.micBindingSaveError)
        XCTAssertEqual(fixture.store.loadAll()["uid-scarlett"]?.channelMode, .sum)
    }

    func testAsyncDeviceDiscoveryDoesNotBlockMainThreadInit() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let queue = DispatchQueue(label: "com.sonarvoice.tests.device-discovery")
        let gate = DispatchSemaphore(value: 0)
        var catalog = fixture.devices.catalog()
        let baseDevices = catalog.devices
        catalog.devices = {
            gate.wait()
            return baseDevices()
        }
        catalog.discoveryQueue = queue

        let model = AppModel(
            audioEngine: fixture.engine,
            profileManager: fixture.manager,
            micBindingStore: fixture.store,
            deviceCatalog: catalog)

        // Init returned immediately without blocking on CoreAudio discovery.
        XCTAssertTrue(model.inputDevices.isEmpty)
        XCTAssertNil(model.currentInputUID)

        // Unblock background discovery, wait for serial queue to finish, then drain main queue.
        gate.signal()
        await withCheckedContinuation { continuation in
            queue.async {
                DispatchQueue.main.async {
                    continuation.resume()
                }
            }
        }

        XCTAssertEqual(model.inputDevices.count, 2)
        XCTAssertEqual(model.currentInputUID, "uid-scarlett")
        XCTAssertEqual(model.currentProfile.id, fixture.scarlettProfile.id)
        XCTAssertEqual(model.inputChannelMode, .channel2)
    }

    func testShouldKeepBufferFrameSizePolicy() {
        XCTAssertFalse(AudioDeviceUtils.shouldKeepBufferFrameSize(nil))
        XCTAssertFalse(AudioDeviceUtils.shouldKeepBufferFrameSize(0))
        XCTAssertFalse(AudioDeviceUtils.shouldKeepBufferFrameSize(32))
        XCTAssertTrue(AudioDeviceUtils.shouldKeepBufferFrameSize(64))
        XCTAssertTrue(AudioDeviceUtils.shouldKeepBufferFrameSize(256))
        XCTAssertTrue(AudioDeviceUtils.shouldKeepBufferFrameSize(512))
        XCTAssertTrue(AudioDeviceUtils.shouldKeepBufferFrameSize(1024))
        XCTAssertFalse(AudioDeviceUtils.shouldKeepBufferFrameSize(2048))
    }
}

private final class FakeInputDevices {
    var devices: [AudioInputDevice] = []
    var defaultUID: String?
    private var deviceListHandlers: [() -> Void] = []
    private var defaultInputHandlers: [() -> Void] = []

    func catalog() -> InputDeviceCatalog {
        InputDeviceCatalog(
            devices: { self.devices },
            defaultUID: { self.defaultUID },
            observeDeviceList: { handler in
                self.deviceListHandlers.append(handler)
                return ListenerToken()
            },
            observeDefaultInput: { handler in
                self.defaultInputHandlers.append(handler)
                return ListenerToken()
            })
    }

    func emitDeviceListChange() {
        deviceListHandlers.forEach { $0() }
    }

    func emitDefaultInputChange() {
        defaultInputHandlers.forEach { $0() }
    }
}

private final class ListenerToken {}
#endif

final class MonoEQProcessingTests: XCTestCase {

    let fs = 48000.0

    func testMonoPeakingGainAtCenterFrequency() {
        let eq = RealtimeParametricEQ()
        eq.apply(bands: [EQBand(type: .peaking, frequency: 1000, gain: 6, q: 1.0)], sampleRate: fs)
        eq.drainCommands()

        let frames = 48000
        var buffer = [Float32](repeating: 0, count: frames)
        for i in 0..<frames {
            buffer[i] = Float32(0.25 * sin(2.0 * .pi * 1000 * Double(i) / fs))
        }
        let settle = 4800
        func rms(_ buf: [Float32]) -> Double {
            var s = 0.0
            for i in settle..<buf.count { s += Double(buf[i]) * Double(buf[i]) }
            return sqrt(s / Double(buf.count - settle))
        }
        let inRMS = rms(buffer)
        buffer.withUnsafeMutableBufferPointer { ptr in
            eq.processMono(ptr.baseAddress!, frameCount: frames)
        }
        let gainDB = 20 * log10(rms(buffer) / inRMS)
        XCTAssertEqual(gainDB, 6.0, accuracy: 0.2)
    }
}
