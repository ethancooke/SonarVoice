import SonarVoiceShmC
import XCTest
@testable import SonarVoiceShared

final class RingTests: XCTestCase {
    private var map: SharedMemoryMap!
    private var sink: SharedMemoryVirtualMicSink!
    private var source: SharedMemoryVirtualMicSource!

    override func setUpWithError() throws {
        let name = "/svt.\(ProcessInfo.processInfo.processIdentifier).\(Int.random(in: 0..<1_000_000))"
        map = try SharedMemoryMap(name: name, create: true, unlinkOnDeinit: true)
        SPSCFloatRing.initializeHeader(map.header)
        sink = SharedMemoryVirtualMicSink(map: map)
        source = SharedMemoryVirtualMicSource(map: map)
    }

    override func tearDown() {
        sink = nil
        source = nil
        map = nil
    }

    func testWraparoundPreservesOrder() {
        let cap = VirtualMicContract.ringCapacityFrames
        var seq: Float32 = 0
        // Park indices near the end of the power-of-two buffer, then drain
        // so the next write straddles the wrap without overflowing capacity.
        writeRamp(count: cap - 5, start: &seq)
        var drain = [Float32](repeating: 0, count: cap - 5)
        drain.withUnsafeMutableBufferPointer { buf in
            XCTAssertEqual(source.ring.readMono(buf.baseAddress!, frameCount: cap - 5), cap - 5)
        }

        let startVal = seq
        writeRamp(count: 20, start: &seq)
        var out = [Float32](repeating: -1, count: 20)
        out.withUnsafeMutableBufferPointer { buf in
            XCTAssertEqual(source.ring.readMono(buf.baseAddress!, frameCount: 20), 20)
        }
        XCTAssertEqual(out.first, startVal)
        XCTAssertEqual(out.last, startVal + 19)
        XCTAssertEqual(source.overrunCount, 0)
    }

    func testOverrunDropsOldestAndCounts() {
        let cap = VirtualMicContract.ringCapacityFrames
        var seq: Float32 = 0
        writeRamp(count: cap, start: &seq)
        XCTAssertEqual(source.overrunCount, 0)
        let readBefore = sv_atomic_load_u64(&map.header.pointee.readIndex)
        writeRamp(count: 8, start: &seq)
        // Producer must not store readIndex (true SPSC).
        XCTAssertEqual(sv_atomic_load_u64(&map.header.pointee.readIndex), readBefore)
        XCTAssertEqual(source.overrunCount, 0)
        var out = [Float32](repeating: 0, count: cap)
        out.withUnsafeMutableBufferPointer { buf in
            _ = source.ring.readMono(buf.baseAddress!, frameCount: cap)
        }
        XCTAssertEqual(source.overrunCount, 1)
        XCTAssertEqual(out.first, 8)
        XCTAssertEqual(out.last, Float32(cap + 7))
    }

    func testSecondInitializeDoesNotZeroLiveIndices() {
        var seq: Float32 = 0
        writeRamp(count: 16, start: &seq)
        let writeBefore = sv_atomic_load_u64(&map.header.pointee.writeIndex)
        XCTAssertEqual(SPSCFloatRing.initializeHeader(map.header), Int32(0))
        XCTAssertEqual(sv_atomic_load_u64(&map.header.pointee.writeIndex), writeBefore)
        XCTAssertEqual(map.header.pointee.magic, SV_SHM_MAGIC)
    }

    func testMemoryEntrySecondViewSeesWrites() throws {
        let region = try AnonymousRingRegion()
        let sink = SharedMemoryVirtualMicSink(region: region)
        var tone: Float32 = 0.5
        sink.write(monoFrames: &tone, frameCount: 1, sampleRate: 48_000)
        let second = try region.mapSecondView()
        defer { sv_ring_region_deallocate(second, UInt64(region.byteCount)) }
        let other = SharedMemoryVirtualMicSource(pointer: second)
        XCTAssertTrue(other.isWriterAlive)
        var out: Float32 = 0
        XCTAssertEqual(other.ring.readMono(&out, frameCount: 1), 1)
        XCTAssertEqual(out, 0.5)
    }

    func testMachServerClientRoundTripAndWriterLease() throws {
        let region = try AnonymousRingRegion()
        var serviceRecv: UInt32 = 0
        var serviceSend: UInt32 = 0
        XCTAssertEqual(sv_session_port_pair(&serviceRecv, &serviceSend), KERN_SUCCESS)
        defer {
            sv_mach_port_release(serviceSend)
            sv_session_port_destroy(serviceRecv)
        }

        let memoryEntry = region.memoryEntry
        let byteCount = UInt64(region.byteCount)
        let serverDone = expectation(description: "Mach server handles 3 requests")
        var serverResults: [Int32] = []

        DispatchQueue.global(qos: .userInitiated).async {
            var writerLease: UInt32 = 0
            var results: [Int32] = []
            for _ in 0..<3 {
                let kr = sv_mach_server_handle_one(serviceRecv, memoryEntry, byteCount, &writerLease)
                results.append(kr)
            }
            if writerLease != 0 {
                sv_mach_port_release(writerLease)
            }
            serverResults = results
            serverDone.fulfill()
        }

        // 1. First client maps the ring over Mach IPC and writes a sample that the server view reads.
        var ptr1: UnsafeMutableRawPointer?
        var size1: UInt64 = 0
        var entry1: UInt32 = 0
        var session1: UInt32 = 0
        let kr1 = sv_mach_client_map_port(serviceSend, &ptr1, &size1, &entry1, &session1)
        XCTAssertEqual(kr1, KERN_SUCCESS, "First Mach client connect failed with kern_return_t \(kr1)")
        XCTAssertNotNil(ptr1)
        XCTAssertEqual(size1, byteCount)
        if let mapped = ptr1 {
            let clientRing = SPSCFloatRing(region: mapped)
            var sample: Float32 = 0.75
            clientRing.writeMono(&sample, frameCount: 1)
            let serverSource = SharedMemoryVirtualMicSource(pointer: region.pointer)
            var readBack: Float32 = 0
            XCTAssertEqual(serverSource.ring.readMono(&readBack, frameCount: 1), 1)
            XCTAssertEqual(readBack, 0.75)
        }

        // 2. Second client while first holds the lease must be rejected with SV_KERN_WRITER_BUSY.
        var ptr2: UnsafeMutableRawPointer?
        var size2: UInt64 = 0
        var entry2: UInt32 = 0
        var session2: UInt32 = 0
        let kr2 = sv_mach_client_map_port(serviceSend, &ptr2, &size2, &entry2, &session2)
        XCTAssertEqual(kr2, SV_KERN_WRITER_BUSY)
        XCTAssertNil(ptr2)

        // 3. Release first client lease; third client must succeed.
        if let mapped = ptr1 {
            sv_ring_region_deallocate(mapped, size1)
        }
        sv_mach_port_release(entry1)
        sv_session_port_destroy(session1)

        var ptr3: UnsafeMutableRawPointer?
        var size3: UInt64 = 0
        var entry3: UInt32 = 0
        var session3: UInt32 = 0
        let kr3 = sv_mach_client_map_port(serviceSend, &ptr3, &size3, &entry3, &session3)
        XCTAssertEqual(kr3, KERN_SUCCESS, "Re-acquire after lease drop failed with \(kr3)")
        if let mapped = ptr3 {
            sv_ring_region_deallocate(mapped, size3)
        }
        sv_mach_port_release(entry3)
        sv_session_port_destroy(session3)

        wait(for: [serverDone], timeout: 5.0)
        XCTAssertEqual(serverResults, [KERN_SUCCESS, SV_KERN_WRITER_BUSY, KERN_SUCCESS])
    }

    func testConnectThrowsWithoutHALService() {
        let missing = "com.sonarvoice.VirtualMic.missing.\(ProcessInfo.processInfo.processIdentifier)"
        XCTAssertThrowsError(try MachRingClient.connect(serviceName: missing)) { error in
            guard case MachRingClientError.lookupOrMapFailed = error else {
                XCTFail("expected lookup failure, got \(error)")
                return
            }
        }
    }

    func testImageSigningInfoResolvesCurrentImageAndFailsClosedOnMissingPath() {
        var adhoc: Int32 = 0
        var team = [CChar](repeating: 0, count: 64)
        let ok = sv_image_signing_info(nil, &adhoc, &team, team.count)
        XCTAssertEqual(ok, 1)
        let teamString = String(cString: team)
        XCTAssertTrue(adhoc == 1 || !teamString.isEmpty,
                      "Expected test image to be ad-hoc or carry a Team ID")

        var missingAdhoc: Int32 = 1
        let missingOk = sv_image_signing_info("/nonexistent/SonarVoice.driver", &missingAdhoc, &team, team.count)
        XCTAssertEqual(missingOk, 0)
        XCTAssertEqual(missingAdhoc, 0)
    }

    func testHostileCapacityDoesNotChangeOwnedGeometry() {
        map.header.pointee.ringCapacityFrames = 0xFFFF_FFFD
        let poisoned = SPSCFloatRing(region: map.pointer)
        XCTAssertEqual(poisoned.capacity, VirtualMicContract.ringCapacityFrames)
        XCTAssertEqual(poisoned.mask, VirtualMicContract.ringCapacityFrames - 1)

        var seq: Float32 = 40
        writeRamp(count: 4, start: &seq)
        var out = [Float32](repeating: -1, count: 4)
        out.withUnsafeMutableBufferPointer { buf in
            XCTAssertEqual(poisoned.readMono(buf.baseAddress!, frameCount: 4), 4)
        }
        XCTAssertEqual(out, [40, 41, 42, 43])
    }

    func testSecondWriterRejectedUntilLeaseDies() {
        var lease: UInt32 = 0
        var recv1: UInt32 = 0
        var send1: UInt32 = 0
        XCTAssertEqual(sv_session_port_pair(&recv1, &send1), KERN_SUCCESS)
        XCTAssertEqual(sv_writer_lease_try_acquire(&lease, send1), KERN_SUCCESS)

        var recv2: UInt32 = 0
        var send2: UInt32 = 0
        XCTAssertEqual(sv_session_port_pair(&recv2, &send2), KERN_SUCCESS)
        XCTAssertEqual(sv_writer_lease_try_acquire(&lease, send2), SV_KERN_WRITER_BUSY)

        sv_session_port_destroy(recv1)
        XCTAssertEqual(sv_writer_lease_try_acquire(&lease, send2), KERN_SUCCESS)

        sv_session_port_destroy(recv2)
        if lease != 0 {
            sv_mach_port_release(lease)
        }
    }

    func testTeamIdPolicyFailClosedOnSignedBuildWithoutTeam() {
        XCTAssertEqual(sv_team_id_policy(0, 0, "ABCDE", "ABCDE"), 0)
        XCTAssertEqual(sv_team_id_policy(1, 1, nil, nil), 1)
        XCTAssertEqual(sv_team_id_policy(1, 0, nil, "ABCDE"), 0)
        XCTAssertEqual(sv_team_id_policy(1, 0, "ABCDE", nil), 0)
        XCTAssertEqual(sv_team_id_policy(1, 0, "ABCDE", "ABCDE"), 1)
        XCTAssertEqual(sv_team_id_policy(1, 0, "ABCDE", "XXXXX"), 0)
    }

    func testUnderrunFillsSilenceAndCounts() {
        var one: Float32 = 1.5
        sink.write(monoFrames: &one, frameCount: 1, sampleRate: 48_000)
        var out = [Float32](repeating: 9, count: 4)
        out.withUnsafeMutableBufferPointer { buf in
            let got = source.ring.readMono(buf.baseAddress!, frameCount: 4)
            XCTAssertEqual(got, 1)
        }
        XCTAssertEqual(out[0], 1.5)
        XCTAssertEqual(out[1], 0)
        XCTAssertEqual(out[2], 0)
        XCTAssertEqual(out[3], 0)
        XCTAssertEqual(source.underrunCount, 1)
    }

    func testStaleHeartbeatReadsSilence() {
        var tone: Float32 = 0.25
        sink.write(monoFrames: &tone, frameCount: 1, sampleRate: 48_000)
        XCTAssertTrue(source.isWriterAlive)

        let stale = HostTime.now() &- HostTime.nanosecondsToTicks(500_000_000)
        sv_atomic_store_u64(&map.header.pointee.heartbeatHostTime, stale)
        XCTAssertFalse(source.isWriterAlive)

        var out = [Float32](repeating: 7, count: 4)
        out.withUnsafeMutableBufferPointer { buf in
            source.readInput(into: buf.baseAddress!, frames: 2, channels: 2)
        }
        XCTAssertEqual(out, [0, 0, 0, 0])
    }

    func testStereoDupDuplicatesMono() {
        let frames: [Float32] = [0.1, 0.2, 0.3]
        frames.withUnsafeBufferPointer { buf in
            sink.write(monoFrames: buf.baseAddress!, frameCount: 3, sampleRate: 48_000)
        }
        var out = [Float32](repeating: 0, count: 6)
        out.withUnsafeMutableBufferPointer { buf in
            source.readInput(into: buf.baseAddress!, frames: 3, channels: 2)
        }
        XCTAssertEqual(out[0], 0.1)
        XCTAssertEqual(out[1], 0.1)
        XCTAssertEqual(out[2], 0.2)
        XCTAssertEqual(out[3], 0.2)
        XCTAssertEqual(out[4], 0.3)
        XCTAssertEqual(out[5], 0.3)
    }

    func testMonoReadDoesNotDuplicate() {
        sink.setChannelMode(.mono)
        XCTAssertEqual(source.publishedChannelMode, .mono)
        let frames: [Float32] = [-0.5, 0.5]
        frames.withUnsafeBufferPointer { buf in
            sink.write(monoFrames: buf.baseAddress!, frameCount: 2, sampleRate: 44_100)
        }
        XCTAssertEqual(source.publishedSampleRateHz, 44_100)
        var out = [Float32](repeating: 0, count: 2)
        out.withUnsafeMutableBufferPointer { buf in
            source.readInput(into: buf.baseAddress!, frames: 2, channels: 1)
        }
        XCTAssertEqual(out[0], -0.5)
        XCTAssertEqual(out[1], 0.5)
    }

    func testEmptyRingWithoutHeartbeatIsSilence() {
        var out = [Float32](repeating: 3, count: 2)
        out.withUnsafeMutableBufferPointer { buf in
            source.readInput(into: buf.baseAddress!, frames: 1, channels: 2)
        }
        XCTAssertEqual(out, [0, 0])
    }

    private func writeRamp(count: Int, start: inout Float32) {
        var buf = [Float32](repeating: 0, count: count)
        for i in 0..<count {
            buf[i] = start + Float32(i)
        }
        start += Float32(count)
        buf.withUnsafeBufferPointer { ptr in
            sink.write(monoFrames: ptr.baseAddress!, frameCount: count, sampleRate: 48_000)
        }
    }
}
