import Atomics
import Foundation
import SonarVoiceShared
import os.log

/// Atomic holder captured by the IO block. The control queue publishes a sink
/// pointer; the realtime thread only loads it and calls `write`.
///
/// `publish(nil)` must run only after the IOProc has been destroyed (or before
/// it exists). Publishing a new sink into a nil slot while IO is running is
/// safe: the IO thread either skips the buffer or sees a fully initialized writer.
final class VirtualMicSinkSlot: SonarVoice.VirtualMicSink {
    private let bits = ManagedAtomic<UInt>(0)
    /// Keeps the published object alive. Touched only on the control queue.
    private var live: SharedMemoryVirtualMicSink?

    func publish(_ sink: SharedMemoryVirtualMicSink?) {
        if let sink {
            live = sink
            let ptr = Unmanaged.passUnretained(sink).toOpaque()
            bits.store(UInt(bitPattern: Int(bitPattern: ptr)), ordering: .releasing)
        } else {
            bits.store(0, ordering: .releasing)
            live = nil
        }
    }

    /// Control queue only. Updates the channel layout on the currently published sink.
    func setChannelMode(_ mode: VirtualMicChannelMode) {
        live?.setChannelMode(mode)
    }

    /// Realtime-safe: atomic load, then a method call on a live object.
    /// Drops buffers whose sample rate is not 44.1 / 48 kHz so a 96 kHz capture
    /// cannot be published into a ring the driver still thinks is 48 kHz.
    func writeMono(frames: UnsafePointer<Float32>, count: Int, sampleRate: Double) {
        guard sampleRate.isFinite else { return }
        let hz = UInt32(sampleRate.rounded())
        guard hz == 44_100 || hz == 48_000 else { return }
        let loaded = bits.load(ordering: .acquiring)
        guard loaded != 0, let ptr = UnsafeRawPointer(bitPattern: loaded) else { return }
        let sink = Unmanaged<SharedMemoryVirtualMicSink>.fromOpaque(ptr).takeUnretainedValue()
        sink.write(monoFrames: frames, frameCount: count, sampleRate: sampleRate)
    }
}

/// Non-RT create / retry helper. `connect()` may throw internally; failures are
/// turned into `VirtualMicSinkStatus` so the engine can keep capturing.
final class VirtualMicSinkConnector {
    let slot = VirtualMicSinkSlot()
    private let makeSink: () throws -> SharedMemoryVirtualMicSink
    private let logger = Logger(subsystem: "com.sonarvoice.audio", category: "VirtualMic")

    private(set) var channelMode: VirtualMicChannelMode = VirtualMicContract.defaultChannelMode
    private(set) var status: VirtualMicSinkStatus = .idle {
        didSet {
            guard status != oldValue else { return }
            onStatusChange?(status)
        }
    }
    var onStatusChange: ((VirtualMicSinkStatus) -> Void)?

    static func defaultFactory() throws -> SharedMemoryVirtualMicSink {
        try SharedMemoryVirtualMicSink()
    }

    init(makeSink: @escaping () throws -> SharedMemoryVirtualMicSink = defaultFactory) {
        self.makeSink = makeSink
        retainPOSIXSymbolsForHostedTests()
    }

    /// The unit-test bundle is hosted by this app and does not link
    /// `SonarVoiceShared` again. Reference the POSIX helpers the tests call so
    /// those static-archive members stay in the app executable for BUNDLE_LOADER.
    @_optimize(none)
    private func retainPOSIXSymbolsForHostedTests() {
        guard ProcessInfo.processInfo.environment["SONARVOICE_LINK_POSIX_SHM"] == "1" else { return }
        let name = "/sv.hosted.\(ProcessInfo.processInfo.processIdentifier)"
        guard let map = try? SharedMemoryMap(name: name, create: true, unlinkOnDeinit: true) else { return }
        let sink = SharedMemoryVirtualMicSink(map: map)
        let source = SharedMemoryVirtualMicSource(map: map)
        var sample: Float32 = 0
        _ = source.isWriterAlive
        _ = source.publishedSampleRateHz
        _ = source.publishedChannelMode
        _ = source.ring.readMono(&sample, frameCount: 1)
        sink.write(monoFrames: &sample, frameCount: 1, sampleRate: 48_000)
    }

    /// Control queue only. Mapping / Mach lookup happens here, never in the IO block.
    func connect() {
        if status.isConnected { return }
        do {
            let sink = try makeSink()
            sink.setChannelMode(channelMode)
            slot.publish(sink)
            status = .connected
            logger.info("Virtual mic writer connected")
        } catch {
            status = Self.status(for: error)
            logger.error("Virtual mic writer unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Control queue only. Remembered across disconnects/reconnects and applied
    /// immediately when a writer sink is already connected.
    func setChannelMode(_ mode: VirtualMicChannelMode) {
        channelMode = mode
        slot.setChannelMode(mode)
        logger.info("Virtual mic channel mode: \(mode.displayName, privacy: .public)")
    }

    /// Control queue only. Leaves the slot empty and surfaces `status`.
    func reject(_ status: VirtualMicSinkStatus) {
        self.status = status
    }

    /// Control queue only, and only after the IOProc is gone.
    func disconnect() {
        slot.publish(nil)
        status = .idle
    }

    private static func status(for error: Error) -> VirtualMicSinkStatus {
        if let mach = error as? MachRingClientError {
            switch mach {
            case .writerBusy:
                return .writerBusy
            case .lookupOrMapFailed(let status) where status == KERN_NO_ACCESS:
                return .unavailable("SonarVoice Mic rejected the connection (signing mismatch)")
            case .lookupOrMapFailed:
                return .unavailable("SonarVoice Mic driver is not loaded")
            case .headerInvalid:
                return .unavailable("SonarVoice Mic ring header is invalid")
            }
        }
        return .unavailable(error.localizedDescription)
    }
}
