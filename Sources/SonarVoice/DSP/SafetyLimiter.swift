import Foundation
import Atomics

/// Transparent peak limiter used as a last stage before the virtual-mic sink.
///
/// When enabled, samples whose absolute value exceeds `ceiling` (linear,
/// default just below 0 dBFS) are hard-clipped to that ceiling. When disabled
/// or when every sample is already under the ceiling, the buffer is untouched
/// (bit-exact pass-through).
///
/// Realtime-safe: no allocations, no locks. Ceiling/enable are atomics written
/// from the control queue and read on the IO thread.
public final class SafetyLimiter {

    /// Linear ceiling just under digital full scale (≈ −0.09 dBFS).
    public static let defaultCeiling: Float = 0.99

    let enabled = ManagedAtomic<Bool>(true)
    let ceilingBits = ManagedAtomic<UInt32>(Float(0.99).bitPattern)

    public init() {}

    public func setEnabled(_ isEnabled: Bool) {
        enabled.store(isEnabled, ordering: .relaxed)
    }

    public func setCeiling(_ linear: Float) {
        let clamped = max(0.1, min(linear, 1.0))
        ceilingBits.store(clamped.bitPattern, ordering: .relaxed)
    }

    /// Clips `buffer[0..<count]` in place to ±ceiling when enabled.
    public func process(_ buffer: UnsafeMutablePointer<Float32>, count: Int) {
        guard enabled.load(ordering: .relaxed), count > 0 else { return }
        let ceiling = Float(bitPattern: ceilingBits.load(ordering: .relaxed))
        for i in 0..<count {
            let x = buffer[i]
            if x > ceiling {
                buffer[i] = ceiling
            } else if x < -ceiling {
                buffer[i] = -ceiling
            }
        }
    }

    /// Pure helper for tests: clip a single sample.
    public static func clip(_ sample: Float, ceiling: Float) -> Float {
        if sample > ceiling { return ceiling }
        if sample < -ceiling { return -ceiling }
        return sample
    }
}
