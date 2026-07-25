import Darwin
import Foundation

/// Converts mach absolute time units to seconds.
///
/// ## Why this is its own type
///
/// Two separate traps meet here, and both fail silently rather than loudly.
///
/// First, the ratio is not 1:1. On this Apple Silicon Mac `mach_timebase_info`
/// reports 125/3, because the counter ticks at 24 MHz rather than 1 GHz. Treating a
/// tick as a nanosecond understates every duration by a factor of about 41.
///
/// Second - and this is the part that is easy to get wrong - `rusage_info_v4`'s
/// `ri_user_time` and `ri_system_time` are in **mach absolute time units, not
/// nanoseconds**, despite reading like nanosecond counters and despite
/// `ri_proc_start_abstime` being the only field whose name says so. Interpreting them
/// as nanoseconds produced 2.4% for a process that `top` reported at 84%, verified
/// against a busy loop known to peg exactly one core.
///
/// Nothing about either mistake throws or crashes; the numbers are simply wrong. So
/// the conversion lives in one testable place and `ProcessSamplerTests` pins the
/// arithmetic against a fixed timebase.
public struct MachTimebase: Sendable, Equatable {
    public let numer: UInt32
    public let denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        // A zero denominator would divide by zero, and a zero numerator would report
        // every duration as instant. Neither should happen; neither is allowed to.
        self.numer = numer == 0 ? 1 : numer
        self.denom = denom == 0 ? 1 : denom
    }

    /// The timebase of the machine this process is running on.
    public static let host: MachTimebase = {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        return MachTimebase(numer: info.numer, denom: info.denom)
    }()

    /// Apple Silicon's 24 MHz counter, used by tests so the arithmetic is pinned
    /// rather than dependent on whichever machine runs them.
    public static let appleSilicon = MachTimebase(numer: 125, denom: 3)

    /// A 1:1 timebase, as found on Intel Macs.
    public static let identity = MachTimebase(numer: 1, denom: 1)

    public func nanoseconds(fromMachAbsolute value: UInt64) -> Double {
        Double(value) * Double(numer) / Double(denom)
    }

    public func seconds(fromMachAbsolute value: UInt64) -> Double {
        nanoseconds(fromMachAbsolute: value) / 1_000_000_000
    }
}
