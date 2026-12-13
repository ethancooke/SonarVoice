import SonarVoiceShmC

/// Concrete `VirtualMicSink` the app should construct after both PRs merge.
///
/// Mapping happens in `init` (not realtime). After that, `write` / `touchHeartbeat`
/// only store atomics and copy floats — no locks, no allocation, no ObjC.
public final class SharedMemoryVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private enum Storage {
        case posix(SharedMemoryMap)
        case mach(MachRingClient)
        case anonymous(AnonymousRingRegion)
    }

    private let storage: Storage
    private let ring: SPSCFloatRing

    public init(map: SharedMemoryMap) {
        storage = .posix(map)
        ring = map.ring
    }

    public init(client: MachRingClient) {
        storage = .mach(client)
        ring = client.ring
    }

    public init(region: AnonymousRingRegion) {
        storage = .anonymous(region)
        ring = region.ring
    }

    /// Opens the HAL Mach service and maps the memory entry. Call from a non-RT
    /// setup path. Throws if the driver is not loaded or the lookup fails —
    /// do not swallow this; clients would otherwise hear only silence.
    public convenience init() throws {
        self.init(client: try MachRingClient.connect())
    }

    /// Realtime-safe.
    public func write(monoFrames: UnsafePointer<Float32>, frameCount: Int, sampleRate: Double) {
        let hz = UInt32(sampleRate.rounded())
        if hz == 44_100 || hz == 48_000 {
            sv_atomic_store_u32(&ring.header.pointee.sampleRateHz, hz)
        }
        ring.writeMono(monoFrames, frameCount: frameCount)
        touchHeartbeat()
    }

    public func setChannelMode(_ mode: VirtualMicChannelMode) {
        sv_atomic_store_u32(&ring.header.pointee.channelMode, mode.rawValue)
        touchHeartbeat()
    }

    public func touchHeartbeat() {
        sv_atomic_store_u64(&ring.header.pointee.heartbeatHostTime, HostTime.now())
    }
}

/// Driver-side / test-side reader. Not part of the app protocol.
public final class SharedMemoryVirtualMicSource: @unchecked Sendable {
    private let header: UnsafeMutablePointer<SVShmHeader>
    public let ring: SPSCFloatRing

    public init(map: SharedMemoryMap) {
        header = map.header
        ring = map.ring
    }

    public init(region: AnonymousRingRegion) {
        header = region.header
        ring = region.ring
    }

    public init(pointer: UnsafeMutableRawPointer) {
        header = pointer.assumingMemoryBound(to: SVShmHeader.self)
        ring = SPSCFloatRing(region: pointer)
    }

    public var isHeaderValid: Bool {
        header.pointee.magic == SV_SHM_MAGIC && header.pointee.version == SV_SHM_VERSION
    }

    public var isWriterAlive: Bool {
        guard isHeaderValid else { return false }
        let beat = sv_atomic_load_u64(&header.pointee.heartbeatHostTime)
        if beat == 0 { return false }
        let now = HostTime.now()
        let deltaTicks = now &- beat
        return HostTime.ticksToNanoseconds(deltaTicks) < SV_HEARTBEAT_STALE_NS
    }

    public var publishedSampleRateHz: UInt32 {
        sv_atomic_load_u32(&header.pointee.sampleRateHz)
    }

    public var publishedChannelMode: VirtualMicChannelMode {
        let raw = sv_atomic_load_u32(&header.pointee.channelMode)
        return VirtualMicChannelMode(rawValue: raw) ?? .stereoDup
    }

    public var overrunCount: UInt64 {
        sv_atomic_load_u64(&header.pointee.overrunCount)
    }

    public var underrunCount: UInt64 {
        sv_atomic_load_u64(&header.pointee.underrunCount)
    }

    /// Realtime-safe HAL `ReadInput` helper. Silence when the app is gone, the
    /// header is invalid, or the writer heartbeat is stale.
    public func readInput(into dst: UnsafeMutablePointer<Float32>,
                          frames: Int,
                          channels: Int) {
        guard isHeaderValid, isWriterAlive else {
            let count = frames * max(channels, 1)
            for i in 0..<count { dst[i] = 0 }
            return
        }
        ring.readInterleaved(into: dst, frames: frames, channels: channels)
    }
}
