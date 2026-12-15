import Foundation
import CoreAudio
import SonarVoiceShared

extension VirtualMicChannelMode {
    public static let allModes: [VirtualMicChannelMode] = [.stereoDup, .mono]

    public var displayName: String {
        switch self {
        case .stereoDup: "Stereo (L=R)"
        case .mono: "Mono (1 ch)"
        }
    }
}

/// Lifecycle state of the audio engine, surfaced to the UI layer.
public enum AudioEngineState: Equatable, Sendable {
    case idle
    case starting
    case running
    case failed(String)

    public var description: String {
        switch self {
        case .idle:               "Idle"
        case .starting:           "Starting…"
        case .running:            "Running"
        case .failed(let reason): "Failed: \(reason)"
        }
    }
}

/// Render-thread liveness counters (monotonic, wrapping). Consumers compare
/// successive snapshots: only *changes* are meaningful, never absolute values.
public struct AudioInputActivity: Equatable, Sendable {
    /// Advances on every realtime IO cycle — stops if the HAL stops calling us.
    public var renderCycles: UInt64
    /// Advances on every IO cycle whose captured input held any non-zero sample.
    public var signalCycles: UInt64

    public init(renderCycles: UInt64, signalCycles: UInt64) {
        self.renderCycles = renderCycles
        self.signalCycles = signalCycles
    }
}

/// Narrow boundary between the UI layer and the real-time audio engine.
/// The engine has no SwiftUI/AppKit dependencies; the UI talks to it only through this protocol.
///
/// Threading contract:
/// - All methods are safe to call from the main thread; they hand work off internally.
/// - `onStateChange` is invoked on an arbitrary background queue; the observer is
///   responsible for hopping to the main actor before touching UI state.
public protocol AudioEngineProtocol: AnyObject {
    var state: AudioEngineState { get }
    var onStateChange: ((AudioEngineState) -> Void)? { get set }

    /// Writer-side virtual-mic connection. Independent of `state`: the engine
    /// can be `.running` while this is `.unavailable` or `.writerBusy`.
    var virtualMicStatus: VirtualMicSinkStatus { get }
    var onVirtualMicStatusChange: ((VirtualMicSinkStatus) -> Void)? { get set }

    /// Spectrum snapshots (preEQ dB bins, postEQ dB bins), ~20 Hz while enabled
    /// and running. Called on a background queue.
    var onSpectrum: (([Float], [Float]) -> Void)? { get set }
    /// Enables/disables spectrum capture + analysis entirely (CPU saver).
    func setSpectrumEnabled(_ enabled: Bool)

    func start()
    func stop()

    func setBypass(_ bypassed: Bool)
    func setPreamp(_ db: Double)
    func setOutputGain(_ db: Double)
    func setLimiterEnabled(_ enabled: Bool)

    func loadProfile(_ profile: EQProfile)

    /// Selects the physical input device by UID. Pass nil to follow the system default input.
    func selectInputDevice(uid: String?)
    /// Channel 1 / Channel 2 / L+R sum for the current input device.
    func setInputChannelMode(_ mode: InputChannelMode)
    /// Output channel layout advertised by the virtual mic (`SonarVoice Mic`).
    func setVirtualMicChannelMode(_ mode: VirtualMicChannelMode)

    // MARK: - Level / digital clip

    /// Absolute sample peak of the mixed input (pre-EQ), linear, 1.0 = 0 dBFS.
    func latestInputPeakLinear() -> Float
    func inputClipLatched() -> Bool
    func clearInputClipLatch()

    /// Absolute sample peak after EQ, gain, and limiter (what we hand to the sink).
    func latestOutputPeakLinear() -> Float
    func outputClipLatched() -> Bool
    func clearOutputClipLatch()

    // MARK: - Input liveness

    func inputActivity() -> AudioInputActivity

    // MARK: - Experimental Voice FX & Self-Check Loopback

    func applyVoiceFX(_ settings: VoiceFXSettings)
    func latestVoiceFXMeters() -> VoiceFXMeterSnapshot
    func voicePreviewStatus() -> VoicePreviewStatus
    func startVoicePreviewRecording(durationSeconds: Double)
    func finishVoicePreviewRecordingEarly()
    @discardableResult func startVoicePreviewPlayback() -> Bool
    func stopVoicePreviewPlayback()
    @discardableResult func setVoiceLiveMonitorEnabled(_ enabled: Bool, allowSpeakerOverride: Bool) -> Bool
    func inspectOutputRouteSafety() -> OutputRouteSafety
}

public extension AudioEngineProtocol {
    func applyVoiceFX(_ settings: VoiceFXSettings) {}
    func latestVoiceFXMeters() -> VoiceFXMeterSnapshot { .zero }
    func voicePreviewStatus() -> VoicePreviewStatus { .idle }
    func startVoicePreviewRecording(durationSeconds: Double) {}
    func finishVoicePreviewRecordingEarly() {}
    func startVoicePreviewPlayback() -> Bool { false }
    func stopVoicePreviewPlayback() {}
    func setVoiceLiveMonitorEnabled(_ enabled: Bool, allowSpeakerOverride: Bool) -> Bool { false }
    func inspectOutputRouteSafety() -> OutputRouteSafety { .safeHeadphonesOrExternal(deviceName: "Mock Output") }
}
