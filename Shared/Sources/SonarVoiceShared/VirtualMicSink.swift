@_exported import SonarVoiceShmC

/// Channel layout published in the control block and realized as a HAL stream format.
///
/// Stereo-dup is the default: the app still writes **mono** frames; the driver
/// duplicates L = R so voice-chat downmixes stay centered and recorders never
/// get a one-sided stereo file.
public enum VirtualMicChannelMode: UInt32, Sendable {
    case stereoDup = 0
    case mono = 1

    public var channelCount: UInt32 {
        switch self {
        case .stereoDup: return 2
        case .mono: return 1
        }
    }
}

/// Expected app-side sink protocol.
///
/// The parallel app PR is expected to declare a `VirtualMicSink` with a no-op
/// implementation. After merge, point that protocol at this shape (or delete
/// the app copy and use this one) and construct `SharedMemoryVirtualMicSink`
/// on the audio thread's non-RT setup path:
///
/// ```swift
/// protocol VirtualMicSink: AnyObject {
///     /// Realtime-safe: no locks, no allocation, no Objective-C.
///     func write(monoFrames: UnsafePointer<Float32>, frameCount: Int, sampleRate: Double)
///     func setChannelMode(_ mode: VirtualMicChannelMode)
///     func touchHeartbeat()
/// }
///
/// final class SharedMemoryVirtualMicSink: VirtualMicSink { ... }
/// ```
///
/// Integration after both PRs land:
/// 1. Add `Shared/` as a local Swift package (or compile `SonarVoiceShared` sources into the app).
/// 2. Replace the no-op sink with `try SharedMemoryVirtualMicSink()` on a non-RT thread.
///    That looks up the HAL Mach service and maps a memory entry. Do not `try?` — a
///    missing driver must fail setup, not silently feed silence.
/// 3. From the capture/EQ render callback, call `write(monoFrames:frameCount:sampleRate:)` with the
///    processed mono Float32 buffer and the IO sample rate (44100 or 48000).
/// 4. When the UI toggles mono vs stereo-dup, call `setChannelMode` (non-RT is fine; it only stores
///    an atomic in the header). The driver issues `RequestDeviceConfigurationChange` so clients
///    re-negotiate the stream format.
/// 5. Keep writing (or call `touchHeartbeat()`) at least every ~50 ms while the engine is running
///    so the driver does not treat the writer as stale and emit silence.
public protocol VirtualMicSink: AnyObject {
    /// Realtime-safe: no locks, no allocation, no Objective-C messaging.
    func write(monoFrames: UnsafePointer<Float32>, frameCount: Int, sampleRate: Double)

    /// Stores the desired HAL channel layout. Safe from any thread; not required on the IO path.
    func setChannelMode(_ mode: VirtualMicChannelMode)

    /// Realtime-safe heartbeat ping when you have no new frames but the engine is still live.
    func touchHeartbeat()
}

public enum VirtualMicContract {
    /// HAL Mach service listed in `AudioServerPlugIn_MachServices`.
    public static let machServiceName = "com.sonarvoice.VirtualMic.ipc"
    /// POSIX name used by in-process tests only (mode 0600).
    public static let shmName = "/com.sonarvoice.mic"
    public static let magic = SV_SHM_MAGIC
    public static let version = SV_SHM_VERSION
    public static let headerSize = Int(SV_HEADER_SIZE)
    public static let ringCapacityFrames = Int(SV_RING_CAPACITY_FRAMES)
    public static let supportedSampleRates: [UInt32] = [44_100, 48_000]
    public static let defaultSampleRateHz: UInt32 = 48_000
    public static let defaultChannelMode = VirtualMicChannelMode.stereoDup
    public static let deviceName = "SonarVoice Mic"
    public static let deviceUID = "com.sonarvoice.VirtualMic"
    public static let modelUID = "com.sonarvoice.VirtualMic.model"
    public static let manufacturer = "SonarVoice"
    public static let bundleIdentifier = "com.sonarvoice.driver"
}
