import Foundation
import CoreAudio
import AudioToolbox
import Atomics
import os.log

/// Acoustic feedback safety assessment of the system default output route (#13).
public enum OutputRouteSafety: Equatable, Sendable {
    case safeHeadphonesOrExternal(deviceName: String)
    case riskyBuiltInSpeakers(deviceName: String)
    case unknown
}

/// Lock-free 5-second self-check recorder/player and headphone-gated live monitor (#13).
///
/// Realtime contract:
/// - `captureProcessedMono(_:count:sampleRate:)` runs on the HAL input IO thread:
///   zero locks, zero allocations, zero Objective-C, zero logging, zero dispatch.
/// - Playback and live monitor output use `AudioToolbox` `AudioQueueNewOutput`.
public final class VoicePreviewRecorder {

    public static let maxDurationSeconds: Double = 5.0

    private static let logger = Logger(subsystem: "com.sonarvoice.audio", category: "VoicePreview")
    private static let headphoneDataSourceFourCC: UInt32 = 0x6864_706E // 'hdpn'
    private static let playbackBufferCount = 3
    private static let playbackBufferFrames = 1024
    private static let liveBufferCount = 3
    private static let liveBufferFrames = 256

    // MARK: - Preallocated RT Storage & Atomics

    private let maxClipFrames: Int
    private let clipBuffer: UnsafeMutablePointer<Float32>
    private let liveRing: SampleRing

    private let isCapturingClip = ManagedAtomic<Int>(0)
    private let capturedFrames = ManagedAtomic<Int>(0)
    private let targetFrames = ManagedAtomic<Int>(0)
    private let capturedSampleRateBits = ManagedAtomic<UInt64>(48_000.0.bitPattern)
    private let requestedDurationBits = ManagedAtomic<UInt64>(5.0.bitPattern)
    private let isLiveMonitorActive = ManagedAtomic<Int>(0)
    private let isPlayingClip = ManagedAtomic<Int>(0)

    // MARK: - Non-RT AudioQueue State (guarded by controlLock; NEVER touched on HAL IO thread)

    private let controlLock = NSLock()
    private var playbackQueue: AudioQueueRef?
    private var playbackContext: PlaybackQueueContext?
    private var liveQueue: AudioQueueRef?
    private var liveContext: LiveMonitorQueueContext?
    private var liveSampleRate: Double = 0

    public init(maxSampleRate: Double = 96_000) {
        let safeMaxRate = (maxSampleRate.isFinite && maxSampleRate > 0) ? maxSampleRate : 96_000.0
        let capacity = max(1, Int((Self.maxDurationSeconds * safeMaxRate).rounded(.up)))
        self.maxClipFrames = capacity
        self.clipBuffer = .allocate(capacity: capacity)
        self.clipBuffer.initialize(repeating: 0, count: capacity)
        self.liveRing = SampleRing(capacity: 16_384)
    }

    deinit {
        shutdown()
        clipBuffer.deinitialize(count: maxClipFrames)
        clipBuffer.deallocate()
    }

    // MARK: - Realtime Audio-Thread Tap

    /// Appends processed mono frames on the HAL realtime IO thread.
    /// Zero allocations, zero locks, zero ObjC, zero logging.
    public func captureProcessedMono(_ samples: UnsafePointer<Float32>, count: Int, sampleRate: Double) {
        guard count > 0 else { return }

        if isCapturingClip.load(ordering: .acquiring) != 0 {
            let current = capturedFrames.load(ordering: .relaxed)
            var target = min(targetFrames.load(ordering: .relaxed), maxClipFrames)

            if current == 0, sampleRate.isFinite, sampleRate > 0 {
                let initialRate = Double(bitPattern: capturedSampleRateBits.load(ordering: .relaxed))
                if abs(initialRate - sampleRate) > 0.5 {
                    capturedSampleRateBits.store(sampleRate.bitPattern, ordering: .relaxed)
                    let duration = Double(bitPattern: requestedDurationBits.load(ordering: .relaxed))
                    let adjusted = min(max(1, Int((duration * sampleRate).rounded())), maxClipFrames)
                    targetFrames.store(adjusted, ordering: .relaxed)
                    target = adjusted
                }
            }

            let remaining = target - current
            if remaining > 0 {
                let toCopy = min(count, remaining)
                clipBuffer.advanced(by: current).update(from: samples, count: toCopy)
                let updated = current + toCopy
                capturedFrames.store(updated, ordering: .releasing)
                if updated >= target {
                    isCapturingClip.store(0, ordering: .releasing)
                }
            } else {
                isCapturingClip.store(0, ordering: .releasing)
            }
        }

        if isLiveMonitorActive.load(ordering: .acquiring) != 0 {
            liveRing.writeMono(samples, frames: count)
        }
    }

    // MARK: - CoreAudio Output Route Safety Check

    /// Inspects the current default output device to guard live monitoring against speaker feedback loops.
    public static func inspectDefaultOutputSafety() -> OutputRouteSafety {
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return .unknown
        }

        let name = queryDeviceName(deviceID)
        let transport = queryUInt32Property(
            deviceID,
            selector: kAudioDevicePropertyTransportType,
            scope: kAudioObjectPropertyScopeGlobal
        )
        let dataSource = queryUInt32Property(
            deviceID,
            selector: kAudioDevicePropertyDataSource,
            scope: kAudioObjectPropertyScopeOutput
        )
        return classifyOutputRoute(
            deviceName: name,
            transportType: transport,
            outputDataSource: dataSource
        )
    }

    static func classifyOutputRoute(
        deviceName: String?,
        transportType: UInt32?,
        outputDataSource: UInt32?
    ) -> OutputRouteSafety {
        let resolvedName = (deviceName?.isEmpty == false) ? deviceName! : "Default Output"
        guard transportType != nil || deviceName != nil else {
            return .unknown
        }
        if transportType == kAudioDeviceTransportTypeBuiltIn {
            let isWiredHeadphones = outputDataSource == headphoneDataSourceFourCC
            let nameIndicatesHeadphones = resolvedName.localizedCaseInsensitiveContains("Headphone")
            if !isWiredHeadphones && !nameIndicatesHeadphones {
                return .riskyBuiltInSpeakers(deviceName: resolvedName)
            }
        }
        return .safeHeadphonesOrExternal(deviceName: resolvedName)
    }

    // MARK: - Non-RT Recording & Playback Control

    public func startRecording(durationSeconds: Double = 5.0, currentSampleRate: Double = 48_000) {
        controlLock.lock()
        stopPlaybackLocked()

        let safeRate = (currentSampleRate.isFinite && currentSampleRate > 0) ? currentSampleRate : 48_000.0
        let rawDuration = (durationSeconds.isFinite && durationSeconds > 0)
            ? durationSeconds
            : Self.maxDurationSeconds
        let clampedDuration = min(max(rawDuration, 0.05), Self.maxDurationSeconds)
        let frames = min(max(1, Int((clampedDuration * safeRate).rounded())), maxClipFrames)

        isCapturingClip.store(0, ordering: .releasing)
        capturedFrames.store(0, ordering: .releasing)
        capturedSampleRateBits.store(safeRate.bitPattern, ordering: .relaxed)
        requestedDurationBits.store(clampedDuration.bitPattern, ordering: .relaxed)
        targetFrames.store(frames, ordering: .releasing)
        isCapturingClip.store(1, ordering: .releasing)
        controlLock.unlock()
    }

    public func finishRecordingEarly() {
        isCapturingClip.store(0, ordering: .releasing)
    }

    public var hasRecordedClip: Bool {
        isCapturingClip.load(ordering: .acquiring) == 0
            && capturedFrames.load(ordering: .acquiring) > 0
    }

    public func recordedClipSamples() -> (samples: [Float32], sampleRate: Double) {
        let rateBits = capturedSampleRateBits.load(ordering: .acquiring)
        let rawRate = Double(bitPattern: rateBits)
        let rate = (rawRate.isFinite && rawRate > 0) ? rawRate : 48_000.0
        guard isCapturingClip.load(ordering: .acquiring) == 0 else {
            return (samples: [], sampleRate: rate)
        }
        let count = min(max(0, capturedFrames.load(ordering: .acquiring)), maxClipFrames)
        guard count > 0 else {
            return (samples: [], sampleRate: rate)
        }
        let copied = Array(UnsafeBufferPointer(start: clipBuffer, count: count))
        return (samples: copied, sampleRate: rate)
    }

    @discardableResult
    public func startPlayback() -> Bool {
        controlLock.lock()
        defer { controlLock.unlock() }

        stopPlaybackLocked()
        guard isCapturingClip.load(ordering: .acquiring) == 0 else { return false }

        let total = min(capturedFrames.load(ordering: .acquiring), maxClipFrames)
        guard total > 0 else { return false }

        let rawRate = Double(bitPattern: capturedSampleRateBits.load(ordering: .acquiring))
        let rate = (rawRate.isFinite && rawRate > 0) ? rawRate : 48_000.0
        var format = Self.makeMonoFloat32ASBD(sampleRate: rate)

        let ctx = PlaybackQueueContext(samplesPtr: clipBuffer, totalFrames: total)
        var newQueue: AudioQueueRef?
        let createStatus = AudioQueueNewOutput(
            &format,
            Self.playbackQueueCallback,
            Unmanaged.passUnretained(ctx).toOpaque(),
            nil,
            nil,
            0,
            &newQueue
        )
        guard createStatus == noErr, let queue = newQueue else {
            Self.logger.error("AudioQueueNewOutput (playback) failed (OSStatus: \(createStatus))")
            return false
        }

        let bufferBytes = UInt32(Self.playbackBufferFrames * MemoryLayout<Float32>.size)
        var primedCount = 0
        for _ in 0..<Self.playbackBufferCount {
            var bufRef: AudioQueueBufferRef?
            let allocStatus = AudioQueueAllocateBuffer(queue, bufferBytes, &bufRef)
            guard allocStatus == noErr, let buffer = bufRef else { continue }
            buffer.pointee.mAudioDataByteSize = 0
            if Self.enqueueNextPlaybackSlice(context: ctx, queue: queue, buffer: buffer) {
                primedCount += 1
            }
        }

        guard primedCount > 0 else {
            AudioQueueDispose(queue, true)
            return false
        }

        playbackContext = ctx
        playbackQueue = queue
        isPlayingClip.store(1, ordering: .releasing)

        let startStatus = AudioQueueStart(queue, nil)
        if startStatus != noErr {
            Self.logger.error("AudioQueueStart (playback) failed (OSStatus: \(startStatus))")
            stopPlaybackLocked()
            return false
        }
        return true
    }

    public func stopPlayback() {
        controlLock.lock()
        stopPlaybackLocked()
        controlLock.unlock()
    }

    // MARK: - Live Headphone Monitor Control

    @discardableResult
    public func setLiveMonitorEnabled(
        _ enabled: Bool,
        sampleRate: Double = 48_000,
        allowSpeakerOverride: Bool = false
    ) -> Bool {
        controlLock.lock()
        defer { controlLock.unlock() }

        guard enabled else {
            stopLiveMonitorLocked()
            return true
        }

        let safety = Self.inspectDefaultOutputSafety()
        if case .riskyBuiltInSpeakers = safety, !allowSpeakerOverride {
            stopLiveMonitorLocked()
            return false
        }

        let safeRate = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 48_000.0
        if isLiveMonitorActive.load(ordering: .acquiring) != 0,
           liveQueue != nil,
           abs(liveSampleRate - safeRate) <= 0.5 {
            return true
        }

        stopLiveMonitorLocked()
        drainLiveRing()

        var format = Self.makeMonoFloat32ASBD(sampleRate: safeRate)
        let ctx = LiveMonitorQueueContext(ring: liveRing)
        var newQueue: AudioQueueRef?
        let createStatus = AudioQueueNewOutput(
            &format,
            Self.liveMonitorQueueCallback,
            Unmanaged.passUnretained(ctx).toOpaque(),
            nil,
            nil,
            0,
            &newQueue
        )
        guard createStatus == noErr, let queue = newQueue else {
            Self.logger.error("AudioQueueNewOutput (live monitor) failed (OSStatus: \(createStatus))")
            return false
        }

        let byteCount = Self.liveBufferFrames * MemoryLayout<Float32>.size
        var primed = 0
        for _ in 0..<Self.liveBufferCount {
            var bufRef: AudioQueueBufferRef?
            let allocStatus = AudioQueueAllocateBuffer(queue, UInt32(byteCount), &bufRef)
            guard allocStatus == noErr, let buffer = bufRef else { continue }
            let dst = buffer.pointee.mAudioData.assumingMemoryBound(to: Float32.self)
            dst.update(repeating: 0, count: Self.liveBufferFrames)
            buffer.pointee.mAudioDataByteSize = UInt32(byteCount)
            if AudioQueueEnqueueBuffer(queue, buffer, 0, nil) == noErr {
                primed += 1
            }
        }

        guard primed > 0 else {
            AudioQueueDispose(queue, true)
            return false
        }

        liveContext = ctx
        liveQueue = queue
        liveSampleRate = safeRate
        isLiveMonitorActive.store(1, ordering: .releasing)

        let startStatus = AudioQueueStart(queue, nil)
        if startStatus != noErr {
            Self.logger.error("AudioQueueStart (live monitor) failed (OSStatus: \(startStatus))")
            stopLiveMonitorLocked()
            return false
        }
        return true
    }

    public var isLiveMonitoring: Bool {
        isLiveMonitorActive.load(ordering: .acquiring) != 0
    }

    public func currentStatus() -> VoicePreviewStatus {
        if isCapturingClip.load(ordering: .acquiring) != 0 {
            let current = capturedFrames.load(ordering: .acquiring)
            let target = max(1, targetFrames.load(ordering: .acquiring))
            let progress = min(max(Double(current) / Double(target), 0.0), 1.0)
            return .recording(progress: progress)
        }

        if isPlayingClip.load(ordering: .acquiring) != 0 {
            controlLock.lock()
            if let ctx = playbackContext, let queue = playbackQueue {
                if ctx.isFinished.load(ordering: .acquiring) != 0 {
                    stopPlaybackLocked()
                    controlLock.unlock()
                } else {
                    let progress = Self.computePlaybackProgress(context: ctx, queue: queue)
                    controlLock.unlock()
                    return .playing(progress: progress)
                }
            } else {
                isPlayingClip.store(0, ordering: .releasing)
                controlLock.unlock()
            }
        }

        let frames = capturedFrames.load(ordering: .acquiring)
        if frames > 0 {
            let rawRate = Double(bitPattern: capturedSampleRateBits.load(ordering: .acquiring))
            let safeRate = (rawRate.isFinite && rawRate > 0) ? rawRate : 48_000.0
            return .ready(durationSeconds: Double(frames) / safeRate)
        }

        return .idle
    }

    public func shutdown() {
        isCapturingClip.store(0, ordering: .releasing)
        controlLock.lock()
        stopPlaybackLocked()
        stopLiveMonitorLocked()
        controlLock.unlock()
    }
}

// MARK: - Private AudioQueue Contexts & Helpers

private final class PlaybackQueueContext {
    let samplesPtr: UnsafePointer<Float32>
    let totalFrames: Int
    let enqueuedFrames = ManagedAtomic<Int>(0)
    let completedFrames = ManagedAtomic<Int>(0)
    let inFlightBuffers = ManagedAtomic<Int>(0)
    let isFinished = ManagedAtomic<Int>(0)
    let isStopping = ManagedAtomic<Int>(0)

    init(samplesPtr: UnsafePointer<Float32>, totalFrames: Int) {
        self.samplesPtr = samplesPtr
        self.totalFrames = totalFrames
    }
}

private final class LiveMonitorQueueContext {
    let ring: SampleRing
    let isStopping = ManagedAtomic<Int>(0)

    init(ring: SampleRing) {
        self.ring = ring
    }
}

private extension VoicePreviewRecorder {

    static let playbackQueueCallback: AudioQueueOutputCallback = { userData, queue, buffer in
        guard let userData else { return }
        let ctx = Unmanaged<PlaybackQueueContext>.fromOpaque(userData).takeUnretainedValue()
        guard ctx.isStopping.load(ordering: .acquiring) == 0 else { return }

        let justPlayed = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float32>.size
        if justPlayed > 0 {
            _ = ctx.completedFrames.wrappingIncrementThenLoad(by: justPlayed, ordering: .acquiringAndReleasing)
        }

        if !enqueueNextPlaybackSlice(context: ctx, queue: queue, buffer: buffer) {
            let remainingInFlight = ctx.inFlightBuffers.wrappingDecrementThenLoad(ordering: .acquiringAndReleasing)
            if remainingInFlight <= 0 {
                ctx.isFinished.store(1, ordering: .releasing)
                _ = AudioQueueStop(queue, false)
            }
        }
    }

    @discardableResult
    static func enqueueNextPlaybackSlice(
        context: PlaybackQueueContext,
        queue: AudioQueueRef,
        buffer: AudioQueueBufferRef
    ) -> Bool {
        let wasPreviouslyEnqueued = buffer.pointee.mAudioDataByteSize > 0
        let cursor = context.enqueuedFrames.load(ordering: .relaxed)
        let remaining = context.totalFrames - cursor
        guard remaining > 0 else { return false }

        let capacityFrames = Int(buffer.pointee.mAudioDataBytesCapacity) / MemoryLayout<Float32>.size
        let slice = min(capacityFrames, remaining)
        guard slice > 0 else { return false }

        let dst = buffer.pointee.mAudioData.assumingMemoryBound(to: Float32.self)
        dst.update(from: context.samplesPtr.advanced(by: cursor), count: slice)
        buffer.pointee.mAudioDataByteSize = UInt32(slice * MemoryLayout<Float32>.size)
        context.enqueuedFrames.store(cursor + slice, ordering: .releasing)

        if !wasPreviouslyEnqueued {
            _ = context.inFlightBuffers.wrappingIncrementThenLoad(ordering: .acquiringAndReleasing)
        }

        let status = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        if status != noErr {
            if !wasPreviouslyEnqueued {
                _ = context.inFlightBuffers.wrappingDecrementThenLoad(ordering: .acquiringAndReleasing)
            }
            return false
        }
        return true
    }

    static let liveMonitorQueueCallback: AudioQueueOutputCallback = { userData, queue, buffer in
        guard let userData else { return }
        let ctx = Unmanaged<LiveMonitorQueueContext>.fromOpaque(userData).takeUnretainedValue()
        guard ctx.isStopping.load(ordering: .acquiring) == 0 else { return }

        let frames = Int(buffer.pointee.mAudioDataBytesCapacity) / MemoryLayout<Float32>.size
        guard frames > 0 else { return }
        let dst = buffer.pointee.mAudioData.assumingMemoryBound(to: Float32.self)
        let got = ctx.ring.read(into: dst, maxCount: frames)
        if got < frames {
            dst.advanced(by: got).update(repeating: 0, count: frames - got)
        }
        buffer.pointee.mAudioDataByteSize = UInt32(frames * MemoryLayout<Float32>.size)
        _ = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
    }

    static func computePlaybackProgress(context: PlaybackQueueContext, queue: AudioQueueRef) -> Double {
        let total = max(1, context.totalFrames)
        var timeStamp = AudioTimeStamp()
        let status = AudioQueueGetCurrentTime(queue, nil, &timeStamp, nil)
        if status == noErr,
           (timeStamp.mFlags.rawValue & AudioTimeStampFlags.sampleTimeValid.rawValue) != 0,
           timeStamp.mSampleTime.isFinite,
           timeStamp.mSampleTime >= 0 {
            return min(max(timeStamp.mSampleTime / Double(total), 0.0), 1.0)
        }
        let completed = context.completedFrames.load(ordering: .acquiring)
        return min(max(Double(completed) / Double(total), 0.0), 1.0)
    }

    func stopPlaybackLocked() {
        isPlayingClip.store(0, ordering: .releasing)
        playbackContext?.isStopping.store(1, ordering: .releasing)
        if let queue = playbackQueue {
            _ = AudioQueueStop(queue, true)
            _ = AudioQueueDispose(queue, true)
        }
        playbackQueue = nil
        playbackContext = nil
    }

    func stopLiveMonitorLocked() {
        isLiveMonitorActive.store(0, ordering: .releasing)
        liveContext?.isStopping.store(1, ordering: .releasing)
        if let queue = liveQueue {
            _ = AudioQueueStop(queue, true)
            _ = AudioQueueDispose(queue, true)
        }
        liveQueue = nil
        liveContext = nil
        liveSampleRate = 0
        drainLiveRing()
    }

    func drainLiveRing() {
        var scratch = [Float32](repeating: 0, count: 256)
        scratch.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            while liveRing.read(into: base, maxCount: buf.count) > 0 {}
        }
    }

    static func makeMonoFloat32ASBD(sampleRate: Double) -> AudioStreamBasicDescription {
        let bytesPerSample = UInt32(MemoryLayout<Float32>.size)
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerSample,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerSample,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    static func queryDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr -> OSStatus in
            AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfString = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    static func queryUInt32Property(
        _ deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value)
        guard status == noErr else { return nil }
        return value
    }
}
