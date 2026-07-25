import Darwin
import Foundation

/// Raw CPU tick counters, exactly as `host_statistics` returns them.
///
/// Kept as a separate value so the delta arithmetic is testable against recorded
/// counters without needing a live machine.
public struct CPUTicks: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    public var total: UInt64 { user + system + idle + nice }
}

/// Machine-wide CPU utilisation.
///
/// `host_statistics(HOST_CPU_LOAD_INFO)` returns cumulative tick counters, so a
/// percentage is the difference between two samples. The app holds the previous
/// sample anyway, which is why the classic `top -l 1` zero-CPU trap cannot occur
/// here: there is no second invocation to forget.
public struct CPUSampler: Sendable {
    /// Deltas across the whole machine, so this figure legitimately includes
    /// processes whose per-process detail this app is not permitted to read.
    public static func percentages(previous: CPUTicks, current: CPUTicks) -> (busy: Double, user: Double, system: Double)? {
        // Counters are monotonic; anything else means a wrapped or reset counter
        // and the delta is meaningless.
        guard current.total > previous.total else { return nil }
        let totalDelta = Double(current.total - previous.total)
        let userDelta = Double(current.user &- previous.user) + Double(current.nice &- previous.nice)
        let systemDelta = Double(current.system &- previous.system)
        let idleDelta = Double(current.idle &- previous.idle)
        let busy = max(0, min(100, (totalDelta - idleDelta) / totalDelta * 100))
        return (
            busy: busy,
            user: max(0, min(100, userDelta / totalDelta * 100)),
            system: max(0, min(100, systemDelta / totalDelta * 100))
        )
    }

    public init() {}

    public func readTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = UInt32(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    /// Fixed-point load averages divided by the kernel's own scale factor.
    public func readLoadAverage() -> (one: Double, five: Double, fifteen: Double)? {
        guard let raw = SysctlReader.value("vm.loadavg", as: LoadAverageRaw.self), raw.fscale > 0 else {
            return nil
        }
        let scale = Double(raw.fscale)
        return (Double(raw.ldavg.0) / scale, Double(raw.ldavg.1) / scale, Double(raw.ldavg.2) / scale)
    }

    /// Read once at launch, never per tick.
    public func readTopology() -> CPUTopology {
        let logical = Int(SysctlReader.int32("hw.logicalcpu") ?? 1)
        return CPUTopology(
            brand: SysctlReader.string("machdep.cpu.brand_string") ?? "Mac",
            performanceCores: Int(SysctlReader.int32("hw.perflevel0.logicalcpu") ?? 0),
            efficiencyCores: Int(SysctlReader.int32("hw.perflevel1.logicalcpu") ?? 0),
            logicalCores: logical
        )
    }
}
