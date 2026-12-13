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
/// The default `NullVirtualMicSink` is a no-op. Production publishes a
/// `SharedMemoryVirtualMicSink` into `VirtualMicSinkSlot` from the engine
/// control queue (never from the IO block).
public protocol VirtualMicSink: AnyObject {
    func writeMono(frames: UnsafePointer<Float32>, count: Int, sampleRate: Double)
}

/// Drops every buffer. Used when the HAL writer is not connected.
public final class NullVirtualMicSink: VirtualMicSink {
    public init() {}

    public func writeMono(frames: UnsafePointer<Float32>, count: Int, sampleRate: Double) {
        // Intentionally empty: no alloc, no locks, no I/O.
    }
}

/// Connection state of the virtual-mic writer. Independent of engine
/// start/stop: EQ keeps running when the sink is unavailable or busy.
public enum VirtualMicSinkStatus: Equatable, Sendable {
    case idle
    case connected
    case unavailable(String)
    case writerBusy

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    /// Copy the UI can show while EQ keeps running. Nil when there is nothing to report.
    public var userFacingIssue: String? {
        switch self {
        case .idle, .connected:
            nil
        case .writerBusy:
            "SonarVoice Mic is in use by another client. EQ is still running; reconnecting…"
        case .unavailable(let reason):
            "Can't send audio to SonarVoice Mic (\(reason)). EQ is still running; retrying…"
        }
    }
}
