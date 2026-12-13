import SonarVoiceShmC

/// Concrete `VirtualMicSink` the app should construct after both PRs merge.
///
/// Mapping happens in `init` (not realtime). After that, `write` / `touchHeartbeat`
/// only store atomics and copy floats — no locks, no allocation, no ObjC.
public final class SharedMemoryVirtualMicSink: VirtualMicSink, @unchecked Sendable {
    private let map: SharedMemoryMap?
    private let ring: SPSCFloatRing?

    public init(map: SharedMemoryMap?) {
        self.map = map
        self.ring = map?.ring
    }

    /// Opens (and creates if needed) the well-known POSIX shm object.
    public convenience init() {
        self.init(map: try? SharedMemoryMap(name: VirtualMicContract.shmName, create: true))
    }

    /// Realtime-safe. No-ops if the mapping is missing.
    public func write(monoFrames: UnsafePointer<Float32>, frameCount: Int, sampleRate: Double) {
        guard let ring else { return }
        let hz = UInt32(sampleRate.rounded())
        if hz == 44_100 || hz == 48_000 {
            sv_atomic_store_u32(&ring.header.pointee.sampleRateHz, hz)
        }
        ring.writeMono(monoFrames, frameCount: frameCount)
        touchHeartbeat()
    }

    public func setChannelMode(_ mode: VirtualMicChannelMode) {
        guard let ring else { return }
        sv_atomic_store_u32(&ring.header.pointee.channelMode, mode.rawValue)
        touchHeartbeat()
    }

    public func touchHeartbeat() {
        guard let ring else { return }
        sv_atomic_store_u64(&ring.header.pointee.heartbeatHostTime, HostTime.now())
    }
}

/// Driver-side / test-side reader. Not part of the app protocol.
public final class SharedMemoryVirtualMicSource: @unchecked Sendable {
    private let map: SharedMemoryMap
    public let ring: SPSCFloatRing

    public init(map: SharedMemoryMap) {
        self.map = map
        self.ring = map.ring
    }

    public var isHeaderValid: Bool {
        map.header.pointee.magic == SV_SHM_MAGIC && map.header.pointee.version == SV_SHM_VERSION
    }

    public var isWriterAlive: Bool {
        guard isHeaderValid else { return false }
        let beat = sv_atomic_load_u64(&map.header.pointee.heartbeatHostTime)
        if beat == 0 { return false }
        let now = HostTime.now()
        let deltaTicks = now &- beat
        return HostTime.ticksToNanoseconds(deltaTicks) < SV_HEARTBEAT_STALE_NS
    }

    public var publishedSampleRateHz: UInt32 {
        sv_atomic_load_u32(&map.header.pointee.sampleRateHz)
    }

    public var publishedChannelMode: VirtualMicChannelMode {
        let raw = sv_atomic_load_u32(&map.header.pointee.channelMode)
        return VirtualMicChannelMode(rawValue: raw) ?? .stereoDup
    }

    public var overrunCount: UInt64 {
        sv_atomic_load_u64(&map.header.pointee.overrunCount)
    }

    public var underrunCount: UInt64 {
        sv_atomic_load_u64(&map.header.pointee.underrunCount)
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
