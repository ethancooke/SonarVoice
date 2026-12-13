import SonarVoiceShmC

/// Lock-free SPSC ring of mono Float32 frames in a mapped `SVShmHeader` region.
///
/// Producer: the app (`writeMono`). Consumer: the HAL driver (`readMono` /
/// `readInterleaved`). Indices increase monotonically; capacity is a power of
/// two. Overrun drops the oldest unread audio. Underrun fills zeros.
public struct SPSCFloatRing: @unchecked Sendable {
    public let header: UnsafeMutablePointer<SVShmHeader>
    public let samples: UnsafeMutablePointer<Float32>
    public let capacity: Int
    public let mask: Int

    public init(region: UnsafeMutableRawPointer) {
        header = region.assumingMemoryBound(to: SVShmHeader.self)
        samples = sv_ring_base(region)
        let cap = Int(header.pointee.ringCapacityFrames == 0
            ? SV_RING_CAPACITY_FRAMES
            : header.pointee.ringCapacityFrames)
        capacity = cap
        mask = cap - 1
    }

    public static func initializeHeader(
        _ header: UnsafeMutablePointer<SVShmHeader>,
        sampleRateHz: UInt32 = 48_000,
        channelMode: UInt32 = SV_CHANNEL_STEREO_DUP
    ) {
        header.pointee.magic = SV_SHM_MAGIC
        header.pointee.version = SV_SHM_VERSION
        header.pointee.ringCapacityFrames = SV_RING_CAPACITY_FRAMES
        header.pointee.reserved0 = 0
        sv_atomic_store_u32(&header.pointee.channelMode, channelMode)
        sv_atomic_store_u32(&header.pointee.sampleRateHz, sampleRateHz)
        sv_atomic_store_u64(&header.pointee.heartbeatHostTime, 0)
        sv_atomic_store_u64(&header.pointee.writerSequence, 0)
        sv_atomic_store_u64(&header.pointee.writeIndex, 0)
        sv_atomic_store_u64(&header.pointee.readIndex, 0)
        sv_atomic_store_u64(&header.pointee.overrunCount, 0)
        sv_atomic_store_u64(&header.pointee.underrunCount, 0)
    }

    /// Realtime-safe producer. Never allocates. Drops oldest samples on overrun.
    @inline(__always)
    public func writeMono(_ src: UnsafePointer<Float32>, frameCount: Int) {
        guard frameCount > 0 else { return }
        let w = sv_atomic_load_u64(&header.pointee.writeIndex)
        let r = sv_atomic_load_u64(&header.pointee.readIndex)
        let occupied = Int(w &- r)
        var toWrite = frameCount
        var srcPtr = src
        if occupied + toWrite > capacity {
            let drop = occupied + toWrite - capacity
            sv_atomic_store_u64(&header.pointee.readIndex, r &+ UInt64(drop))
            sv_atomic_fetch_add_u64(&header.pointee.overrunCount, 1)
            if toWrite > capacity {
                srcPtr = src.advanced(by: toWrite - capacity)
                toWrite = capacity
            }
        }
        writeAll(srcPtr, count: toWrite, writeIndex: w)
        sv_atomic_store_u64(&header.pointee.writeIndex, w &+ UInt64(toWrite))
        sv_atomic_fetch_add_u64(&header.pointee.writerSequence, 1)
    }

    @inline(__always)
    private func writeAll(_ src: UnsafePointer<Float32>, count: Int, writeIndex: UInt64) {
        let base = Int(writeIndex) & mask
        let first = min(count, capacity - base)
        for i in 0..<first {
            samples[base + i] = src[i]
        }
        if count > first {
            for i in 0..<(count - first) {
                samples[i] = src[first + i]
            }
        }
    }

    /// Realtime-safe consumer of mono frames. Fills silence on underrun.
    @inline(__always)
    @discardableResult
    public func readMono(_ dst: UnsafeMutablePointer<Float32>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = sv_atomic_load_u64(&header.pointee.writeIndex)
        let r = sv_atomic_load_u64(&header.pointee.readIndex)
        let available = Int(w &- r)
        let got = min(frameCount, max(available, 0))
        let base = Int(r) & mask
        let first = min(got, capacity - base)
        for i in 0..<first {
            dst[i] = samples[base + i]
        }
        if got > first {
            for i in 0..<(got - first) {
                dst[first + i] = samples[i]
            }
        }
        if got < frameCount {
            for i in got..<frameCount {
                dst[i] = 0
            }
            sv_atomic_fetch_add_u64(&header.pointee.underrunCount, 1)
        }
        sv_atomic_store_u64(&header.pointee.readIndex, r &+ UInt64(got))
        return got
    }

    /// Expand mono ring frames into interleaved destination (1 = mono, 2 = L=R).
    /// Uses a stack temporary; no heap allocation.
    @inline(__always)
    public func readInterleaved(into dst: UnsafeMutablePointer<Float32>,
                                frames: Int,
                                channels: Int) {
        if channels <= 1 {
            readMono(dst, frameCount: frames)
            return
        }
        var i = 0
        while i < frames {
            let n = min(256, frames - i)
            withUnsafeTemporaryAllocation(of: Float32.self, capacity: n) { buf in
                guard let base = buf.baseAddress else { return }
                readMono(base, frameCount: n)
                for f in 0..<n {
                    let s = base[f]
                    let o = (i + f) * 2
                    dst[o] = s
                    dst[o + 1] = s
                }
            }
            i += n
        }
    }
}
