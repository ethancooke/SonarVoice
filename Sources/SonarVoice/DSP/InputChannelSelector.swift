import Foundation

/// Which physical input channel(s) feed the mono EQ path.
/// Channel 1 is the default — 2-channel interfaces (e.g. Focusrite Scarlett)
/// often carry a single mic on input 1 with silence or a second source on 2.
public enum InputChannelMode: String, Codable, CaseIterable, Sendable, Hashable {
    case channel1
    case channel2
    case sum

    public var displayName: String {
        switch self {
        case .channel1: "Channel 1"
        case .channel2: "Channel 2"
        case .sum:      "L+R Sum"
        }
    }

    /// Packed into a `ManagedAtomic<UInt32>` for the render thread.
    public var rawValueUInt32: UInt32 {
        switch self {
        case .channel1: 0
        case .channel2: 1
        case .sum:      2
        }
    }

    public init(rawValueUInt32: UInt32) {
        switch rawValueUInt32 {
        case 1:  self = .channel2
        case 2:  self = .sum
        default: self = .channel1
        }
    }
}

/// One captured channel as the HAL presents it: a base pointer plus the
/// interleave stride to the next frame of that channel (1 for planar, N for
/// an N-channel interleaved buffer).
public struct CapturedChannel {
    public let samples: UnsafePointer<Float32>
    public let stride: Int

    public init(samples: UnsafePointer<Float32>, stride: Int) {
        self.samples = samples
        self.stride = stride
    }
}

/// Mixes interleaved or planar (deinterleaved) channel buffers down to mono
/// according to `InputChannelMode`. Pure / allocation-free so tests and the
/// IO block share it.
public enum InputChannelSelector {

    /// Writes `frameCount` mono samples into `destination` from an interleaved buffer.
    /// - If `channelCount` is 1, every mode copies that single channel.
    /// - Channel 2 on a 1-channel stream falls back to channel 1.
    /// - Sum is (ch1+ch2)/2 when two or more channels exist, else a copy.
    public static func mix(
        source: UnsafePointer<Float32>,
        frameCount: Int,
        channelCount: Int,
        mode: InputChannelMode,
        destination: UnsafeMutablePointer<Float32>
    ) {
        guard frameCount > 0, channelCount > 0 else { return }
        let channel0 = CapturedChannel(samples: source, stride: channelCount)
        let channel1: CapturedChannel? = channelCount >= 2
            ? CapturedChannel(samples: source + 1, stride: channelCount)
            : nil
        mixStrided(channel0: channel0, channel1: channel1,
                   frameCount: frameCount, mode: mode, destination: destination)
    }

    /// Mixes the first two logical channels. HAL deinterleaved capture uses
    /// stride 1 per mono buffer; interleaved stereo uses stride 2. Missing
    /// `channel1` falls back to channel 0 for `.channel2` and `.sum`.
    public static func mixStrided(
        channel0: CapturedChannel?,
        channel1: CapturedChannel?,
        frameCount: Int,
        mode: InputChannelMode,
        destination: UnsafeMutablePointer<Float32>
    ) {
        guard frameCount > 0, let first = channel0, first.stride > 0 else { return }
        switch mode {
        case .channel1:
            copyStrided(first.samples, stride: first.stride, frames: frameCount, destination: destination)
        case .channel2:
            if let second = channel1, second.stride > 0 {
                copyStrided(second.samples, stride: second.stride, frames: frameCount, destination: destination)
            } else {
                copyStrided(first.samples, stride: first.stride, frames: frameCount, destination: destination)
            }
        case .sum:
            if let second = channel1, second.stride > 0 {
                for frame in 0..<frameCount {
                    let a = first.samples[frame * first.stride]
                    let b = second.samples[frame * second.stride]
                    destination[frame] = (a + b) * 0.5
                }
            } else {
                copyStrided(first.samples, stride: first.stride, frames: frameCount, destination: destination)
            }
        }
    }

    @inline(__always)
    private static func copyStrided(
        _ source: UnsafePointer<Float32>,
        stride: Int,
        frames: Int,
        destination: UnsafeMutablePointer<Float32>
    ) {
        for frame in 0..<frames {
            destination[frame] = source[frame * stride]
        }
    }
}
