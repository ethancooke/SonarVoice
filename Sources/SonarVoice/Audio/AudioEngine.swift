import Foundation
import Accelerate
import CoreAudio
import Atomics
import SonarVoiceShared
import os.log

/// Mic-side audio engine: HAL IOProc on a physical input device → mono mix →
/// parametric EQ → gain → safety limiter → `VirtualMicSink`.
///
/// Platform requirements:
/// - macOS 14.2+ / Apple Silicon (arm64) only
///
/// Capture is **input to input**: we never install a process tap, never mute
/// system output, and never write to an output device. The selected physical
/// microphone is captured on the input scope; processed mono frames are handed
/// to a `VirtualMicSink` (shared-memory ring when the HAL driver is loaded).
///
/// Threading model:
/// - All engine control (start/stop/reconfigure, Core Audio object lifecycle)
///   happens on `controlQueue` (serial). Public methods only enqueue work.
/// - The IO block runs on the HAL's realtime thread: no allocations, no locks,
///   no ObjC. It reads flags with relaxed atomics and mutates only render-local
///   state. The block factory is static so it cannot capture `self`.
final class SonarVoiceAudioEngine: AudioEngineProtocol {

    private let logger = Logger(subsystem: "com.sonarvoice.audio", category: "Engine")
    private let deviceLogger = Logger(subsystem: "com.sonarvoice.audio", category: "DeviceManagement")

    private let controlQueue = DispatchQueue(label: "com.sonarvoice.audio.control", qos: .userInitiated)
    private let controlQueueKey = DispatchSpecificKey<Void>()

    // MARK: - Public State

    private(set) var state: AudioEngineState = .idle {
        didSet {
            guard state != oldValue else { return }
            logger.info("Engine state: \(self.state.description, privacy: .public)")
            onStateChange?(state)
        }
    }
    var onStateChange: ((AudioEngineState) -> Void)?
    var virtualMicStatus: VirtualMicSinkStatus { virtualMic.status }
    var onVirtualMicStatusChange: ((VirtualMicSinkStatus) -> Void)?

    // MARK: - Core Audio objects (touched only on controlQueue)

    private var ioProcID: AudioDeviceIOProcID?
    private var ioProcStarted = false
    private var currentInputDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var selectedInputUID: String?
    private var pendingRestart = false
    private var pendingRestartItem: DispatchWorkItem?
    /// User/engine intent to capture. Device-change debounce only restarts when
    /// this is still true after Stop has run.
    private var wantsRunning = false

    private let virtualMic: VirtualMicSinkConnector
    private let sinkReconnectGeneration = ManagedAtomic<UInt64>(0)
    private static let sinkReconnectDelay: TimeInterval = 2
    /// False when HAL capture is not 44.1 / 48 kHz — do not publish the writer.
    private var wantVirtualMicWriter = false

    // MARK: - Start watchdog

    private let watchdogQueue = DispatchQueue(label: "com.sonarvoice.audio.watchdog", qos: .utility)
    private let startGeneration = ManagedAtomic<UInt64>(0)
    private var startWatchdogItem: DispatchWorkItem?
    private static let startWatchdogTimeout: TimeInterval = 10
    private static let startTimeoutMessage =
        "Engine start timed out after 10 seconds. macOS is likely blocking Microphone " +
        "access (a stale privacy entry often stops matching the app after a Debug rebuild). " +
        "Open Privacy Settings → Microphone and toggle SonarVoice, " +
        "or run `tccutil reset All com.sonarvoice.SonarVoice`, relaunch, re-grant, then Retry."

    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var deviceAliveListener: AudioObjectPropertyListenerBlock?
    private var sampleRateListener: AudioObjectPropertyListenerBlock?

    // MARK: - Render-thread shared state

    /// State shared with the realtime IO block. Gains are published as Float
    /// bit patterns in UInt32 atomics. Mix/scratch buffers are preallocated.
    private final class RenderContext {
        static let mixCapacity = 8192
        let bypassed = ManagedAtomic<Bool>(false)
        let preampGainBits = ManagedAtomic<UInt32>(Float(1.0).bitPattern)
        let outputGainBits = ManagedAtomic<UInt32>(Float(1.0).bitPattern)
        let fadeOut = ManagedAtomic<Bool>(false)
        let channelModeBits = ManagedAtomic<UInt32>(InputChannelMode.channel1.rawValueUInt32)
        var smoothedGain: Float = 0
        var smoothingCoeff: Float = 0.001
        var wasBypassed: Bool = true
        let inputPeakBits = ManagedAtomic<UInt32>(Float(0).bitPattern)
        let inputClipLatched = ManagedAtomic<Bool>(false)
        let outputPeakBits = ManagedAtomic<UInt32>(Float(0).bitPattern)
        let outputClipLatched = ManagedAtomic<Bool>(false)
        let renderCycles = ManagedAtomic<UInt64>(0)
        let inputSignalCycles = ManagedAtomic<UInt64>(0)
        let mixBuffer: UnsafeMutablePointer<Float32>
        let sampleRateBits = ManagedAtomic<UInt64>(48000.bitPattern)

        init() {
            mixBuffer = .allocate(capacity: Self.mixCapacity)
            mixBuffer.initialize(repeating: 0, count: Self.mixCapacity)
        }

        deinit {
            mixBuffer.deallocate()
        }
    }
    private let renderContext = RenderContext()

    private let voiceFX = VoiceFXProcessor()
    private let previewRecorder = VoicePreviewRecorder()
    private let eq = RealtimeParametricEQ()
    private let limiter = SafetyLimiter()
    private var currentVoiceFXSettings: VoiceFXSettings = .neutral
    private var currentBands: [EQBand] = []
    private var currentSampleRate: Double = 48000

    private let analyzer = SpectrumAnalyzer()
    var onSpectrum: (([Float], [Float]) -> Void)? {
        get { analyzer.onSnapshot }
        set { analyzer.onSnapshot = newValue }
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        analyzer.setEnabled(enabled)
        logger.info("Spectrum analysis \(enabled ? "enabled" : "disabled", privacy: .public)")
    }

    func latestInputPeakLinear() -> Float { Float(bitPattern: renderContext.inputPeakBits.load(ordering: .relaxed)) }
    func inputClipLatched() -> Bool { renderContext.inputClipLatched.load(ordering: .relaxed) }
    func clearInputClipLatch() { renderContext.inputClipLatched.store(false, ordering: .relaxed) }

    func latestOutputPeakLinear() -> Float { Float(bitPattern: renderContext.outputPeakBits.load(ordering: .relaxed)) }
    func outputClipLatched() -> Bool { renderContext.outputClipLatched.load(ordering: .relaxed) }
    func clearOutputClipLatch() { renderContext.outputClipLatched.store(false, ordering: .relaxed) }

    func inputActivity() -> AudioInputActivity {
        AudioInputActivity(
            renderCycles: renderContext.renderCycles.load(ordering: .relaxed),
            signalCycles: renderContext.inputSignalCycles.load(ordering: .relaxed))
    }

    func applyVoiceFX(_ settings: VoiceFXSettings) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.currentVoiceFXSettings = settings
            self.voiceFX.apply(settings: settings, sampleRate: self.currentSampleRate)
        }
    }

    func latestVoiceFXMeters() -> VoiceFXMeterSnapshot {
        voiceFX.latestMeterSnapshot()
    }

    func voicePreviewStatus() -> VoicePreviewStatus {
        previewRecorder.currentStatus()
    }

    func startVoicePreviewRecording(durationSeconds: Double) {
        let rate = Double(bitPattern: renderContext.sampleRateBits.load(ordering: .relaxed))
        previewRecorder.startRecording(durationSeconds: durationSeconds, currentSampleRate: rate)
    }

    func finishVoicePreviewRecordingEarly() {
        previewRecorder.finishRecordingEarly()
    }

    @discardableResult
    func startVoicePreviewPlayback() -> Bool {
        previewRecorder.startPlayback()
    }

    func stopVoicePreviewPlayback() {
        previewRecorder.stopPlayback()
    }

    @discardableResult
    func setVoiceLiveMonitorEnabled(_ enabled: Bool, allowSpeakerOverride: Bool) -> Bool {
        let rate = Double(bitPattern: renderContext.sampleRateBits.load(ordering: .relaxed))
        return previewRecorder.setLiveMonitorEnabled(
            enabled,
            sampleRate: rate,
            allowSpeakerOverride: allowSpeakerOverride
        )
    }

    func inspectOutputRouteSafety() -> OutputRouteSafety {
        VoicePreviewRecorder.inspectDefaultOutputSafety()
    }

    private static let gainRangeDB = -24.0...24.0
    private static let gainSmoothingSeconds = 0.015

    init() {
        let connector = VirtualMicSinkConnector()
        self.virtualMic = connector
        controlQueue.setSpecific(key: controlQueueKey, value: ())
        connector.onStatusChange = { [weak self] status in
            self?.onVirtualMicStatusChange?(status)
        }
        logger.info("SonarVoiceAudioEngine initialized (macOS 14.2+ / Apple Silicon, mic path)")
    }

    deinit {
        if DispatchQueue.getSpecific(key: controlQueueKey) != nil {
            stopOnQueue()
        } else {
            controlQueue.sync { self.stopOnQueue() }
        }
    }

    // MARK: - AudioEngineProtocol

    func start() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = true
            self.startOnQueue()
        }
    }

    func stop() {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.wantsRunning = false
            self.stopOnQueue()
        }
    }

    func setBypass(_ bypassed: Bool) {
        renderContext.bypassed.store(bypassed, ordering: .relaxed)
        logger.info("Bypass set to \(bypassed)")
    }

    func setPreamp(_ db: Double) {
        let clamped = min(max(db, Self.gainRangeDB.lowerBound), Self.gainRangeDB.upperBound)
        renderContext.preampGainBits.store(GainMath.linearGain(fromDB: clamped).bitPattern, ordering: .relaxed)
        logger.debug("Preamp set to \(clamped) dB")
    }

    func setOutputGain(_ db: Double) {
        let clamped = min(max(db, Self.gainRangeDB.lowerBound), Self.gainRangeDB.upperBound)
        renderContext.outputGainBits.store(GainMath.linearGain(fromDB: clamped).bitPattern, ordering: .relaxed)
        logger.debug("Output gain set to \(clamped) dB")
    }

    func setLimiterEnabled(_ enabled: Bool) {
        limiter.setEnabled(enabled)
        logger.info("Safety limiter \(enabled ? "enabled" : "disabled", privacy: .public)")
    }

    func loadProfile(_ profile: EQProfile) {
        controlQueue.async { [weak self] in
            guard let self else { return }
            self.currentBands = profile.bands
            let applied = self.eq.apply(bands: profile.bands, sampleRate: self.currentSampleRate)
            let rate = self.currentSampleRate
            self.logger.info("Profile loaded: \(profile.name, privacy: .public) (\(applied) bands @ \(rate) Hz)")
        }
    }

    func selectInputDevice(uid: String?) {
        controlQueue.async { [weak self] in
            guard let self, self.selectedInputUID != uid else { return }
            self.selectedInputUID = uid
            self.deviceLogger.info("Input device selection changed to \(uid ?? "system default", privacy: .public)")
            if self.wantsRunning {
                self.stopOnQueue()
                self.startOnQueue()
            }
        }
    }

    func setInputChannelMode(_ mode: InputChannelMode) {
        renderContext.channelModeBits.store(mode.rawValueUInt32, ordering: .relaxed)
        logger.info("Input channel mode: \(mode.displayName, privacy: .public)")
    }

    func setVirtualMicChannelMode(_ mode: VirtualMicChannelMode) {
        controlQueue.async { [weak self] in self?.virtualMic.setChannelMode(mode) }
    }

    // MARK: - Start / Stop (controlQueue only)

    private func startOnQueue() {
        if case .running = state { return }
        if case .starting = state { return }
        state = .starting
        armStartWatchdog()

        do {
            let inputID = try resolveInputDevice()
            guard let inputUID = AudioDeviceUtils.deviceUID(inputID) else {
                throw AudioEngineError.noInputDevice
            }
            let inputName = AudioDeviceUtils.deviceName(inputID) ?? "unknown"
            let nativeRate = AudioDeviceUtils.nominalSampleRate(inputID) ?? 48_000
            if !AudioDeviceUtils.isVirtualMicCompatibleSampleRate(nativeRate) {
                let target = AudioDeviceUtils.virtualMicCompatibleSampleRate(current: nativeRate)
                deviceLogger.info(
                    "Requesting \(target) Hz from input (device is \(nativeRate) Hz; virtual mic supports 44.1 / 48 kHz)")
                _ = AudioDeviceUtils.requestNominalSampleRate(target, on: inputID)
            }
            var inputRate = AudioDeviceUtils.nominalSampleRate(inputID) ?? nativeRate
            deviceLogger.info("Input device: \(inputName, privacy: .public) (uid: \(inputUID, privacy: .public), \(inputRate) Hz)")

            setBufferFrameSize(512, on: inputID)
            guard let inputFormat = AudioDeviceUtils.requestInputFloat32(inputID, sampleRate: inputRate) else {
                throw AudioEngineError.unsupportedFormat
            }
            if inputFormat.mSampleRate.isFinite, inputFormat.mSampleRate > 0 {
                inputRate = inputFormat.mSampleRate
            }
            deviceLogger.info("""
                Input format: \(inputFormat.mSampleRate) Hz, \
                \(inputFormat.mChannelsPerFrame) ch, \
                flags \(inputFormat.mFormatFlags) (Float32 required)
                """)

            renderContext.smoothingCoeff = GainMath.smoothingCoefficient(
                timeConstant: Self.gainSmoothingSeconds, sampleRate: inputRate)
            renderContext.smoothedGain = 0
            renderContext.sampleRateBits.store(inputRate.bitPattern, ordering: .relaxed)

            currentSampleRate = inputRate
            voiceFX.apply(settings: currentVoiceFXSettings, sampleRate: inputRate)
            voiceFX.requestStateReset()
            eq.apply(bands: currentBands, sampleRate: inputRate)
            eq.requestStateReset()

            analyzer.start(sampleRate: inputRate)

            var newProcID: AudioDeviceIOProcID?
            try check(
                AudioDeviceCreateIOProcIDWithBlock(
                    &newProcID, inputID, nil,
                    Self.makeIOBlock(
                        context: renderContext,
                        voiceFX: voiceFX,
                        eq: eq,
                        limiter: limiter,
                        analyzer: analyzer,
                        previewRecorder: previewRecorder,
                        sink: virtualMic.slot)),
                "AudioDeviceCreateIOProcIDWithBlock")
            guard let procID = newProcID else {
                throw AudioEngineError.coreAudio("AudioDeviceCreateIOProcIDWithBlock", -1)
            }
            ioProcID = procID
            currentInputDeviceID = inputID
            AudioDeviceUtils.restrictIOProcToInputStreams(deviceID: inputID, procID: procID)
            voiceFX.setIOConsumerActive(true)
            eq.setIOConsumerActive(true)
            wantVirtualMicWriter = AudioDeviceUtils.isVirtualMicCompatibleSampleRate(inputRate)
            if wantVirtualMicWriter {
                connectVirtualMicOnQueue()
            } else {
                virtualMic.reject(.unavailable(
                    "input is \(Int(inputRate.rounded())) Hz; SonarVoice Mic only supports 44.1 / 48 kHz"))
            }
            try check(AudioDeviceStart(inputID, procID), "AudioDeviceStart")
            ioProcStarted = true
            installDeviceListeners(inputDeviceID: inputID)
            disarmStartWatchdog()
            state = .running
            let sinkSummary = wantVirtualMicWriter
                ? "virtual mic sink"
                : "local EQ only (rate unsupported by virtual mic)"
            logger.info("Engine running: \(inputName, privacy: .public) → EQ → \(sinkSummary, privacy: .public)")
        } catch {
            disarmStartWatchdog()
            logger.error("Engine start failed: \(error.localizedDescription, privacy: .public)")
            stopOnQueue()
            state = .failed(error.localizedDescription)
        }
    }

    private func armStartWatchdog() {
        let generation = startGeneration.wrappingIncrementThenLoad(ordering: .relaxed)
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.startGeneration.load(ordering: .relaxed) == generation else { return }
            self.logger.error("""
                Start watchdog fired: engine still starting after \
                \(Self.startWatchdogTimeout, privacy: .public)s — likely a stale \
                Microphone TCC entry
                """)
            self.onStateChange?(.failed(Self.startTimeoutMessage))
        }
        startWatchdogItem = item
        watchdogQueue.asyncAfter(deadline: .now() + Self.startWatchdogTimeout, execute: item)
    }

    private func disarmStartWatchdog() {
        startGeneration.wrappingIncrement(ordering: .relaxed)
        startWatchdogItem?.cancel()
        startWatchdogItem = nil
    }

    private func stopOnQueue() {
        cancelPendingRestart()
        disarmStartWatchdog()
        removeDeviceListeners()

        if let procID = ioProcID, currentInputDeviceID != kAudioObjectUnknown {
            if ioProcStarted {
                renderContext.fadeOut.store(true, ordering: .relaxed)
                usleep(40_000)

                let stopStatus = AudioDeviceStop(currentInputDeviceID, procID)
                if stopStatus != noErr { logger.error("AudioDeviceStop failed (OSStatus: \(stopStatus))") }
            }
            let destroyStatus = AudioDeviceDestroyIOProcID(currentInputDeviceID, procID)
            if destroyStatus != noErr { logger.error("AudioDeviceDestroyIOProcID failed (OSStatus: \(destroyStatus))") }
        }
        voiceFX.setIOConsumerActive(false)
        eq.setIOConsumerActive(false)
        previewRecorder.shutdown()
        ioProcID = nil
        ioProcStarted = false
        currentInputDeviceID = kAudioObjectUnknown
        cancelSinkReconnect()
        wantVirtualMicWriter = false
        virtualMic.disconnect()
        analyzer.stop()
        renderContext.fadeOut.store(false, ordering: .relaxed)
        renderContext.inputPeakBits.store(Float(0).bitPattern, ordering: .relaxed)
        renderContext.inputClipLatched.store(false, ordering: .relaxed)
        renderContext.outputPeakBits.store(Float(0).bitPattern, ordering: .relaxed)
        renderContext.outputClipLatched.store(false, ordering: .relaxed)
        logger.info("Engine stopped and Core Audio objects released")
        state = .idle
    }

    // MARK: - Realtime IO block

    /// Builds the realtime IO block. Static factory so the block provably captures
    /// only the render context, EQ, limiter, analyzer, and sink (no `self`).
    private static func makeIOBlock(
        context: RenderContext,
        voiceFX: VoiceFXProcessor,
        eq: RealtimeParametricEQ,
        limiter: SafetyLimiter,
        analyzer: SpectrumAnalyzer,
        previewRecorder: VoicePreviewRecorder,
        sink: SonarVoice.VirtualMicSink
    ) -> AudioDeviceIOBlock {
        return { _, inInputData, _, _, _ in
            let inABL = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            Self.publishInputActivity(context: context, inABL: inABL)

            let mode = InputChannelMode(rawValueUInt32: context.channelModeBits.load(ordering: .relaxed))
            let mix = context.mixBuffer
            let count = Self.mixCapturedInput(
                inABL: inABL,
                mode: mode,
                destination: mix,
                capacity: RenderContext.mixCapacity)
            guard count > 0 else { return }

            Self.publishPeak(mix, count: count, peakBits: context.inputPeakBits, clipLatch: context.inputClipLatched)

            let analyzeThisCycle = analyzer.enabled.load(ordering: .relaxed)
            if analyzeThisCycle {
                analyzer.capturePre(mix, frames: count)
            }

            voiceFX.drainCommands()
            eq.drainCommands()

            let isBypassed = context.bypassed.load(ordering: .relaxed)
            if !isBypassed {
                if context.wasBypassed {
                    voiceFX.resetState()
                    eq.resetState()
                }
                voiceFX.processMono(mix, frameCount: count)
                eq.processMono(mix, frameCount: count)
            }
            context.wasBypassed = isBypassed

            let preampGain = Float(bitPattern: context.preampGainBits.load(ordering: .relaxed))
            let outputGain = Float(bitPattern: context.outputGainBits.load(ordering: .relaxed))
            let fadingOut = context.fadeOut.load(ordering: .relaxed)
            let target: Float = fadingOut ? 0.0 : (isBypassed ? 1.0 : preampGain * outputGain)

            let startGain = context.smoothedGain
            if target == 1.0 && abs(startGain - 1.0) < 1e-6 {
                context.smoothedGain = 1.0
            } else {
                let k = context.smoothingCoeff
                var gain = startGain
                for frame in 0..<count {
                    gain += k * (target - gain)
                    mix[frame] *= gain
                }
                context.smoothedGain = gain
            }

            limiter.process(mix, count: count)

            if analyzeThisCycle {
                analyzer.capturePost(mix, frames: count)
            }

            Self.publishPeak(mix, count: count, peakBits: context.outputPeakBits, clipLatch: context.outputClipLatched)

            let rate = Double(bitPattern: context.sampleRateBits.load(ordering: .relaxed))
            previewRecorder.captureProcessedMono(UnsafePointer(mix), count: count, sampleRate: rate)
            sink.writeMono(frames: UnsafePointer(mix), count: count, sampleRate: rate)
        }
    }

    /// Walks every ABL buffer so deinterleaved HAL capture (one buffer per
    /// channel, `mNumberChannels == 1`) still exposes channel 2 and L+R sum.
    /// Interleaved buffers (one buffer, N channels) keep stride-N addressing.
    /// Returns frames written into `destination`. RT-safe: no allocations.
    private static func mixCapturedInput(
        inABL: UnsafeMutableAudioBufferListPointer,
        mode: InputChannelMode,
        destination: UnsafeMutablePointer<Float32>,
        capacity: Int
    ) -> Int {
        var channel0: UnsafePointer<Float32>?
        var stride0 = 1
        var channel1: UnsafePointer<Float32>?
        var stride1 = 1
        var frames = Int.max
        var assigned = 0
        let bytesPerSample = MemoryLayout<Float32>.size

        for i in 0..<inABL.count {
            let buf = inABL[i]
            guard let data = buf.mData, buf.mDataByteSize > 0 else { continue }
            let channels = max(Int(buf.mNumberChannels), 1)
            let bufferFrames = Int(buf.mDataByteSize) / (bytesPerSample * channels)
            guard bufferFrames > 0 else { continue }
            frames = min(frames, bufferFrames)
            let base = data.assumingMemoryBound(to: Float32.self)
            var channel = 0
            while channel < channels && assigned < 2 {
                if assigned == 0 {
                    channel0 = UnsafePointer(base + channel)
                    stride0 = channels
                } else {
                    channel1 = UnsafePointer(base + channel)
                    stride1 = channels
                }
                assigned += 1
                channel += 1
            }
            if assigned >= 2 { break }
        }

        guard assigned > 0, frames != Int.max else { return 0 }
        let count = min(frames, capacity)
        let first = channel0.map { CapturedChannel(samples: $0, stride: stride0) }
        let second = channel1.map { CapturedChannel(samples: $0, stride: stride1) }
        InputChannelSelector.mixStrided(
            channel0: first, channel1: second,
            frameCount: count, mode: mode, destination: destination)
        return count
    }

    private static func publishInputActivity(
        context: RenderContext,
        inABL: UnsafeMutableAudioBufferListPointer
    ) {
        context.renderCycles.wrappingIncrement(ordering: .relaxed)
        for i in 0..<inABL.count {
            guard let data = inABL[i].mData else { continue }
            let count = Int(inABL[i].mDataByteSize) / MemoryLayout<Float32>.size
            guard count > 0 else { continue }
            var bufferPeak: Float = 0
            vDSP_maxmgv(data.assumingMemoryBound(to: Float32.self), 1, &bufferPeak, vDSP_Length(count))
            if bufferPeak > 0 {
                context.inputSignalCycles.wrappingIncrement(ordering: .relaxed)
                return
            }
        }
    }

    /// Scans a mono buffer. RT-safe: no allocations.
    private static func publishPeak(
        _ buffer: UnsafePointer<Float32>,
        count: Int,
        peakBits: ManagedAtomic<UInt32>,
        clipLatch: ManagedAtomic<Bool>
    ) {
        guard count > 0 else { return }
        var peak: Float = 0
        vDSP_maxmgv(buffer, 1, &peak, vDSP_Length(count))
        peakBits.store(peak.bitPattern, ordering: .relaxed)
        if peak >= 1.0 {
            clipLatch.store(true, ordering: .relaxed)
        }
    }

    /// Kept so ArchitectureInvariantTests can still find `publishOutputPeak` as
    /// the sentinel after `makeIOBlock`.
    private static func publishOutputPeak(
        context: RenderContext,
        buffer: UnsafePointer<Float32>,
        count: Int
    ) {
        publishPeak(buffer, count: count, peakBits: context.outputPeakBits, clipLatch: context.outputClipLatched)
    }

    // MARK: - Device change handling (controlQueue)

    private func installDeviceListeners(inputDeviceID: AudioDeviceID) {
        var defaultAddr = AudioDeviceUtils.address(kAudioHardwarePropertyDefaultInputDevice)
        let defaultBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.selectedInputUID == nil else { return }
            self.scheduleRestart(reason: "system default input device changed")
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, controlQueue, defaultBlock)
        defaultInputListener = defaultBlock

        var aliveAddr = AudioDeviceUtils.address(kAudioDevicePropertyDeviceIsAlive)
        let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if !AudioDeviceUtils.isAlive(self.currentInputDeviceID) {
                self.scheduleRestart(reason: "input device disconnected")
            }
        }
        AudioObjectAddPropertyListenerBlock(inputDeviceID, &aliveAddr, controlQueue, aliveBlock)
        deviceAliveListener = aliveBlock

        var rateAddr = AudioDeviceUtils.address(kAudioDevicePropertyNominalSampleRate)
        let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRestart(reason: "input device sample rate changed")
        }
        AudioObjectAddPropertyListenerBlock(inputDeviceID, &rateAddr, controlQueue, rateBlock)
        sampleRateListener = rateBlock
    }

    private func removeDeviceListeners() {
        if let block = defaultInputListener {
            var addr = AudioDeviceUtils.address(kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, controlQueue, block)
            defaultInputListener = nil
        }
        if currentInputDeviceID != kAudioObjectUnknown {
            if let block = deviceAliveListener {
                var addr = AudioDeviceUtils.address(kAudioDevicePropertyDeviceIsAlive)
                AudioObjectRemovePropertyListenerBlock(currentInputDeviceID, &addr, controlQueue, block)
            }
            if let block = sampleRateListener {
                var addr = AudioDeviceUtils.address(kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(currentInputDeviceID, &addr, controlQueue, block)
            }
        }
        deviceAliveListener = nil
        sampleRateListener = nil
    }

    private func scheduleRestart(reason: String) {
        guard !pendingRestart else { return }
        pendingRestartItem?.cancel()
        pendingRestart = true
        deviceLogger.info("Engine restart scheduled (\(reason, privacy: .public))")
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRestart = false
            self.pendingRestartItem = nil
            guard self.wantsRunning else { return }
            self.stopOnQueue()
            self.startOnQueue()
        }
        pendingRestartItem = item
        controlQueue.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func cancelPendingRestart() {
        pendingRestartItem?.cancel()
        pendingRestartItem = nil
        pendingRestart = false
    }

    // MARK: - Helpers (controlQueue)

    private func resolveInputDevice() throws -> AudioDeviceID {
        if let uid = selectedInputUID, !AudioDeviceUtils.isVirtualMicUID(uid) {
            if let id = AudioDeviceUtils.deviceID(forUID: uid) {
                return id
            }
            deviceLogger.warning("Selected input device \(uid, privacy: .public) not found; falling back to system default")
        }
        guard let defaultID = AudioDeviceUtils.defaultInputDeviceID() else {
            throw AudioEngineError.noInputDevice
        }
        return defaultID
    }

    // MARK: - Virtual mic writer (controlQueue)

    private func connectVirtualMicOnQueue() {
        guard wantVirtualMicWriter else { return }
        virtualMic.connect()
        if !virtualMic.status.isConnected {
            scheduleSinkReconnect()
        }
    }

    private func scheduleSinkReconnect() {
        let generation = sinkReconnectGeneration.wrappingIncrementThenLoad(ordering: .relaxed)
        controlQueue.asyncAfter(deadline: .now() + Self.sinkReconnectDelay) { [weak self] in
            guard let self else { return }
            guard self.wantsRunning, self.wantVirtualMicWriter else { return }
            guard self.sinkReconnectGeneration.load(ordering: .relaxed) == generation else { return }
            self.virtualMic.connect()
            if !self.virtualMic.status.isConnected {
                self.scheduleSinkReconnect()
            }
        }
    }

    private func cancelSinkReconnect() {
        sinkReconnectGeneration.wrappingIncrement(ordering: .relaxed)
    }

    private func setBufferFrameSize(_ frames: UInt32, on deviceID: AudioObjectID) {
        let current = AudioDeviceUtils.bufferFrameSize(deviceID)
        if AudioDeviceUtils.shouldKeepBufferFrameSize(current), let current {
            deviceLogger.info("Keeping device buffer frame size (\(current) frames)")
            return
        }
        var addr = AudioDeviceUtils.address(kAudioDevicePropertyBufferFrameSize)
        var value = frames
        let status = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        if status != noErr {
            deviceLogger.warning("Could not set buffer frame size to \(frames) (OSStatus: \(status)) — using device default")
        }
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw AudioEngineError.coreAudio(operation, status)
        }
    }

    enum AudioEngineError: LocalizedError {
        case coreAudio(String, OSStatus)
        case permissionDenied
        case noInputDevice
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .coreAudio(let operation, let status):
                "\(operation) failed (OSStatus: \(status))"
            case .permissionDenied:
                "Microphone permission is required."
            case .noInputDevice:
                "No suitable input device available."
            case .unsupportedFormat:
                "The audio format from the input device is not supported."
            }
        }
    }
}
