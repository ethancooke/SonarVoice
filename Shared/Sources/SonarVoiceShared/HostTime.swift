import Darwin

/// Cached `mach_timebase_info` so the IO path never calls it.
public enum HostTime {
    private static let info: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb
    }()

    @inline(__always)
    public static func now() -> UInt64 {
        mach_absolute_time()
    }

    @inline(__always)
    public static func ticksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        ticks &* UInt64(info.numer) / UInt64(info.denom)
    }

    @inline(__always)
    public static func nanosecondsToTicks(_ ns: UInt64) -> UInt64 {
        ns &* UInt64(info.denom) / UInt64(info.numer)
    }

    @inline(__always)
    public static func hostClockFrequencyHz() -> Double {
        (Double(info.denom) / Double(info.numer)) * 1.0e9
    }
}
