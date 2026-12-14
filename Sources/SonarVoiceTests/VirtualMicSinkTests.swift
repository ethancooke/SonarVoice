import XCTest
import SonarVoiceShared
@testable import SonarVoice

final class VirtualMicSinkTests: XCTestCase {
    private var map: SharedMemoryMap!

    override func setUpWithError() throws {
        let name = "/svt.app.\(ProcessInfo.processInfo.processIdentifier).\(Int.random(in: 0..<1_000_000))"
        map = try SharedMemoryMap(name: name, create: true, unlinkOnDeinit: true)
    }

    override func tearDown() {
        map = nil
    }

    func testCreateFailureSurfacesUnavailableAndWritesNowhere() {
        let connector = VirtualMicSinkConnector {
            throw MachRingClientError.lookupOrMapFailed(1)
        }
        connector.connect()
        guard case .unavailable(let reason) = connector.status else {
            return XCTFail("expected unavailable, got \(connector.status)")
        }
        XCTAssertTrue(reason.contains("not loaded"))
        XCTAssertFalse(connector.status.isConnected)

        var frame: Float32 = 0.9
        connector.slot.writeMono(frames: &frame, count: 1, sampleRate: 48_000)

        let source = SharedMemoryVirtualMicSource(map: map)
        var out: Float32 = 7
        XCTAssertEqual(source.ring.readMono(&out, frameCount: 1), 0)
        XCTAssertEqual(out, 0)
    }

    func testWriterBusySurfacesStatusWithoutPublishing() {
        let connector = VirtualMicSinkConnector {
            throw MachRingClientError.writerBusy
        }
        connector.connect()
        XCTAssertEqual(connector.status, .writerBusy)
        XCTAssertEqual(
            connector.status.userFacingIssue,
            "SonarVoice Mic is in use by another client. EQ is still running; reconnecting…")

        var frame: Float32 = 0.5
        connector.slot.writeMono(frames: &frame, count: 1, sampleRate: 48_000)
        let source = SharedMemoryVirtualMicSource(map: map)
        var out: Float32 = 3
        XCTAssertEqual(source.ring.readMono(&out, frameCount: 1), 0)
    }

    func testReconnectPublishesPOSIXSinkAndAppPathFramesRoundTrip() throws {
        var attempts = 0
        let map = try XCTUnwrap(self.map)
        let connector = VirtualMicSinkConnector {
            attempts += 1
            if attempts == 1 {
                throw MachRingClientError.writerBusy
            }
            return SharedMemoryVirtualMicSink(map: map)
        }

        connector.connect()
        XCTAssertEqual(connector.status, .writerBusy)

        connector.connect()
        XCTAssertEqual(connector.status, .connected)
        XCTAssertEqual(attempts, 2)

        let frames: [Float32] = [0.1, 0.2, 0.3, -0.4]
        frames.withUnsafeBufferPointer { buf in
            connector.slot.writeMono(frames: buf.baseAddress!, count: frames.count, sampleRate: 48_000)
        }

        let source = SharedMemoryVirtualMicSource(map: map)
        XCTAssertTrue(source.isWriterAlive)
        XCTAssertEqual(source.publishedSampleRateHz, 48_000)
        var out = [Float32](repeating: 0, count: frames.count)
        out.withUnsafeMutableBufferPointer { buf in
            XCTAssertEqual(source.ring.readMono(buf.baseAddress!, frameCount: frames.count), frames.count)
        }
        XCTAssertEqual(out, frames)
    }

    func testDisconnectClearsSlot() throws {
        let map = try XCTUnwrap(self.map)
        let connector = VirtualMicSinkConnector {
            SharedMemoryVirtualMicSink(map: map)
        }
        connector.connect()
        XCTAssertEqual(connector.status, .connected)
        connector.disconnect()
        XCTAssertEqual(connector.status, .idle)

        var frame: Float32 = 1
        connector.slot.writeMono(frames: &frame, count: 1, sampleRate: 48_000)
        let source = SharedMemoryVirtualMicSource(map: map)
        var out: Float32 = 9
        XCTAssertEqual(source.ring.readMono(&out, frameCount: 1), 0)
    }

    func testUnsupportedSampleRateDoesNotEnterRing() throws {
        let map = try XCTUnwrap(self.map)
        let connector = VirtualMicSinkConnector {
            SharedMemoryVirtualMicSink(map: map)
        }
        connector.connect()
        XCTAssertEqual(connector.status, .connected)

        var frame: Float32 = 0.75
        connector.slot.writeMono(frames: &frame, count: 1, sampleRate: 96_000)

        let source = SharedMemoryVirtualMicSource(map: map)
        XCTAssertEqual(source.publishedSampleRateHz, 48_000)
        var out: Float32 = 5
        XCTAssertEqual(source.ring.readMono(&out, frameCount: 1), 0)
        XCTAssertEqual(out, 0)
    }

    func testRejectSurfacesStatusWithoutPublishing() {
        let connector = VirtualMicSinkConnector {
            throw MachRingClientError.lookupOrMapFailed(1)
        }
        connector.reject(.unavailable("input is 96000 Hz; SonarVoice Mic only supports 44.1 / 48 kHz"))
        guard case .unavailable(let reason) = connector.status else {
            return XCTFail("expected unavailable, got \(connector.status)")
        }
        XCTAssertTrue(reason.contains("96000"))
        XCTAssertFalse(connector.status.isConnected)
    }

    func testChannelModeSetBeforeConnectAppliesOnConnectAndReconnect() throws {
        let map = try XCTUnwrap(self.map)
        let connector = VirtualMicSinkConnector {
            SharedMemoryVirtualMicSink(map: map)
        }
        let source = SharedMemoryVirtualMicSource(map: map)
        XCTAssertEqual(source.publishedChannelMode, .stereoDup)

        connector.setChannelMode(.mono)
        XCTAssertEqual(connector.channelMode, .mono)
        // Not connected yet, so shared header has not been mutated.
        XCTAssertEqual(source.publishedChannelMode, .stereoDup)

        connector.connect()
        XCTAssertEqual(connector.status, .connected)
        XCTAssertEqual(source.publishedChannelMode, .mono)

        // Reset shared header manually, disconnect, and reconnect to verify
        // the remembered channel mode is re-applied on reconnect.
        connector.disconnect()
        SharedMemoryVirtualMicSink(map: map).setChannelMode(.stereoDup)
        XCTAssertEqual(source.publishedChannelMode, .stereoDup)

        connector.connect()
        XCTAssertEqual(connector.status, .connected)
        XCTAssertEqual(source.publishedChannelMode, .mono)
    }

    func testChannelModeSetAfterConnectAppliesImmediately() throws {
        let map = try XCTUnwrap(self.map)
        let connector = VirtualMicSinkConnector {
            SharedMemoryVirtualMicSink(map: map)
        }
        let source = SharedMemoryVirtualMicSource(map: map)

        connector.connect()
        XCTAssertEqual(connector.status, .connected)
        XCTAssertEqual(source.publishedChannelMode, .stereoDup)

        connector.setChannelMode(.mono)
        XCTAssertEqual(source.publishedChannelMode, .mono)

        connector.setChannelMode(.stereoDup)
        XCTAssertEqual(source.publishedChannelMode, .stereoDup)
    }

    func testAudioEngineDeallocatesSafelyAfterStopAndLoadProfile() {
        let profile = EQProfile(
            name: "Deinit Test",
            bands: [EQBand(type: .peaking, frequency: 1000, gain: 3, q: 1)]
        )
        for _ in 0..<25 {
            weak var weakEngine: SonarVoiceAudioEngine?
            autoreleasepool {
                let engine = SonarVoiceAudioEngine()
                weakEngine = engine
                engine.loadProfile(profile)
                engine.setVirtualMicChannelMode(.mono)
                engine.selectInputDevice(uid: "nonexistent-uid")
                engine.stop()
            }
            // Wait briefly for any in-flight controlQueue work to release its
            // local strong reference if it upgraded `[weak self]` mid-flight.
            let deadline = Date().addingTimeInterval(2.0)
            while weakEngine != nil && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
            XCTAssertNil(weakEngine, "SonarVoiceAudioEngine should deallocate cleanly without trapping")
        }
    }
}
