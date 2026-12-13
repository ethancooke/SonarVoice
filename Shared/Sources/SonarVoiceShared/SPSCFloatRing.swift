import SonarVoiceShmC

/// Lock-free SPSC ring of mono Float32 frames in a mapped `SVShmHeader` region.
///
/// Producer: the app (`writeMono`) — only advances `writeIndex`.
/// Consumer: the HAL driver (`readMono` / `readInterleaved`) — only advances
/// `readIndex`. If the producer laps the consumer, the consumer skips to the
/// latest `capacity` frames and increments `overrunCount`.
///
/// Indices increase monotonically; capacity is a power of two. Underrun fills zeros.
public struct SPSCFloatRing: @unchecked Sendable {
    public let header: UnsafeMutablePointer<SVShmHeader>
    public let samples: UnsafeMutablePointer<Float32>
    public let capacity: Int
    public let mask: Int

    /// Geometry is the compile-time `SV_RING_CAPACITY_FRAMES`. Never read
    /// `header.ringCapacityFrames`: that field lives in the RW mapping and a
    /// hostile client can store a non-power-of-two or huge value that would
    /// trap `Int(...)` or index past the allocated ring inside `coreaudiod`.
    public init(region: UnsafeMutableRawPointer) {
        header = region.assumingMemoryBound(to: SVShmHeader.self)
        samples = sv_ring_base(region)
        capacity = Int(SV_RING_CAPACITY_FRAMES)
        mask = capacity - 1
    }

    /// Idempotent. Uses a CAS on `magic` so a second opener never zeros a live header.
    @discardableResult
    public static func initializeHeader(
        _ header: UnsafeMutablePointer<SVShmHeader>,
        sampleRateHz: UInt32 = 48_000,
        channelMode: UInt32 = SV_CHANNEL_STEREO_DUP
    ) -> Int32 {
        sv_header_initialize_once(header, sampleRateHz, channelMode)
    }

    /// Realtime-safe producer. Never allocates. Never stores `readIndex`.
    @inline(__always)
    public func writeMono(_ src: UnsafePointer<Float32>, frameCount: Int) {
        guard frameCount > 0 else { return }
        var srcPtr = src
        var toWrite = frameCount
        if toWrite > capacity {
            srcPtr = src.advanced(by: toWrite - capacity)
            toWrite = capacity
        }
        let w = sv_atomic_load_u64(&header.pointee.writeIndex)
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
    /// `readIndex` is stored only here.
    @inline(__always)
    @discardableResult
    public func readMono(_ dst: UnsafeMutablePointer<Float32>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = sv_atomic_load_u64(&header.pointee.writeIndex)
        var r = sv_atomic_load_u64(&header.pointee.readIndex)
        var occupied = w &- r
        let cap64 = UInt64(capacity)
        if occupied > cap64 {
            r = w &- cap64
            occupied = cap64
            sv_atomic_fetch_add_u64(&header.pointee.overrunCount, 1)
        }
        let got = min(frameCount, Int(occupied))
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
