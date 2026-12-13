import Foundation

/// Destination for processed **mono** float frames after EQ, gain, and the
/// optional safety limiter.
///
/// **Realtime-safe contract** — `writeMono` is called from the Core Audio HAL
/// IO thread. Implementations MUST:
/// - allocate nothing (no `malloc`, Swift `Array` growth, or `String` work)
/// - take no locks (mutexes, `NSLock`, dispatch, or sleeping)
/// - perform no Objective-C messaging that can allocate or take locks
/// - copy or drop frames immediately; never wait on the consumer
/// - treat `frames` as valid only for the duration of the call
///
/// The default `NullVirtualMicSink` is a no-op. The HAL virtual-mic driver
/// (shared-memory ring in `Shared/`) will supply a real implementation after
/// that work lands; this protocol is the integration seam.
public protocol VirtualMicSink: AnyObject {
    func writeMono(frames: UnsafePointer<Float32>, count: Int, sampleRate: Double)
}

/// Drops every buffer. Used until the virtual-mic driver writer is wired.
public final class NullVirtualMicSink: VirtualMicSink {
    public init() {}

    public func writeMono(frames: UnsafePointer<Float32>, count: Int, sampleRate: Double) {
        // Intentionally empty: no alloc, no locks, no I/O.
    }
}
