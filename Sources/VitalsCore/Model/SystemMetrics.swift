import Foundation

// This file defines the whole system-health surface of the product.
//
// There is deliberately no thermal field of any kind. Die temperature, fan
// speed, and thermal pressure are out of scope by decision, not by limitation,
// so the model has nowhere to put one.

/// Memory pressure as macOS itself reports it. This, not raw used percentage,
/// decides whether the memory reading is presented as a problem: raw used% on
/// macOS reads alarmingly high while the machine is completely healthy.
public enum MemoryPressure: Int, Comparable, Sendable, CaseIterable {
    case nominal = 1
    case warning = 2
    case critical = 4

    public static func < (lhs: MemoryPressure, rhs: MemoryPressure) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .nominal: "Nominal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

public struct CPUTopology: Equatable, Sendable {
    public let brand: String
    public let performanceCores: Int
    public let efficiencyCores: Int
    public let logicalCores: Int

    public init(brand: String, performanceCores: Int, efficiencyCores: Int, logicalCores: Int) {
        self.brand = brand
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.logicalCores = logicalCores
    }

    /// "10P + 4E cores", or just a core count on Intel where there is one perf level.
    public var coreSummary: String {
        if performanceCores > 0 && efficiencyCores > 0 {
            return "\(performanceCores)P + \(efficiencyCores)E cores"
        }
        return "\(logicalCores) cores"
    }

    /// The ceiling for a per-process CPU figure, since those are reported as
    /// share of one core. On a 14-core machine one process can legitimately
    /// read 310%, and the machine's ceiling is 1400%.
    public var perProcessCeiling: Double { Double(logicalCores) * 100 }
}

public struct CPULoad: Equatable, Sendable {
    /// Share of the whole machine that was busy between the last two samples,
    /// 0-100 normalised across every core.
    ///
    /// Nil until there are two samples to difference, which is the case on the very
    /// first tick after launch. It renders as "measuring…" rather than 0%, because 0%
    /// busy is a claim and this is an absence - the same rule the network rate follows.
    public let busyPercent: Double?
    public let userPercent: Double?
    public let systemPercent: Double?
    /// One, five and fifteen minute load averages. Shown next to instantaneous
    /// CPU because the two legitimately disagree: load counts waiting work,
    /// CPU% counts running work.
    public let loadAverage: (one: Double, five: Double, fifteen: Double)

    public init(
        busyPercent: Double?,
        userPercent: Double?,
        systemPercent: Double?,
        loadAverage: (one: Double, five: Double, fifteen: Double)
    ) {
        self.busyPercent = busyPercent
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.loadAverage = loadAverage
    }

    public static func == (lhs: CPULoad, rhs: CPULoad) -> Bool {
        lhs.busyPercent == rhs.busyPercent
            && lhs.userPercent == rhs.userPercent
            && lhs.systemPercent == rhs.systemPercent
            && lhs.loadAverage == rhs.loadAverage
    }
}

public struct MemoryUsage: Equatable, Sendable {
    public let total: ByteCount
    /// App memory + wired + compressed, which is what Activity Monitor calls
    /// "Memory Used".
    public let used: ByteCount
    public let appMemory: ByteCount
    public let wired: ByteCount
    public let compressed: ByteCount
    /// Free + inactive + speculative + purgeable: memory the system can hand
    /// out without pushing anything to swap.
    public let available: ByteCount
    public let pressure: MemoryPressure
    public let swapUsed: ByteCount
    public let swapTotal: ByteCount
    /// The page size this reading was computed with. Carried so a test can prove
    /// the sampler used the host's real page size rather than assuming 4096.
    public let pageSize: Int

    public init(
        total: ByteCount,
        used: ByteCount,
        appMemory: ByteCount,
        wired: ByteCount,
        compressed: ByteCount,
        available: ByteCount,
        pressure: MemoryPressure,
        swapUsed: ByteCount,
        swapTotal: ByteCount,
        pageSize: Int
    ) {
        self.total = total
        self.used = used
        self.appMemory = appMemory
        self.wired = wired
        self.compressed = compressed
        self.available = available
        self.pressure = pressure
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
        self.pageSize = pageSize
    }

    public var usedFraction: Double { used.fraction(of: total) ?? 0 }
    public var availableFraction: Double { available.fraction(of: total) ?? 0 }
}

public struct BatteryState: Equatable, Sendable {
    public enum PowerSource: Equatable, Sendable {
        case battery
        case acPower
    }

    public let percent: Int
    public let isCharging: Bool
    public let powerSource: PowerSource
    /// Seconds to full when charging, or to empty when discharging. Nil while
    /// macOS is still working out an estimate - never rendered as 0:00.
    public let secondsRemaining: Int?
    public let cycleCount: Int?
    /// Raw maximum capacity over design capacity.
    public let healthPercent: Int?

    public init(
        percent: Int,
        isCharging: Bool,
        powerSource: PowerSource,
        secondsRemaining: Int?,
        cycleCount: Int?,
        healthPercent: Int?
    ) {
        self.percent = percent
        self.isCharging = isCharging
        self.powerSource = powerSource
        self.secondsRemaining = secondsRemaining
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
    }
}

public struct NetworkThroughput: Equatable, Sendable {
    public let interface: String
    public let bytesInPerSecond: Double
    public let bytesOutPerSecond: Double
    public let gateway: String?

    public init(interface: String, bytesInPerSecond: Double, bytesOutPerSecond: Double, gateway: String?) {
        self.interface = interface
        self.bytesInPerSecond = bytesInPerSecond
        self.bytesOutPerSecond = bytesOutPerSecond
        self.gateway = gateway
    }
}

public struct DiskCapacity: Equatable, Sendable {
    public let volumeName: String
    public let total: ByteCount
    /// Space the system considers available for important usage - the figure
    /// that matches what a user can actually write, without the sealed-snapshot
    /// trap that makes `/` look 97% free.
    public let available: ByteCount

    public init(volumeName: String, total: ByteCount, available: ByteCount) {
        self.volumeName = volumeName
        self.total = total
        self.available = available
    }

    public var used: ByteCount { total - available }
    public var usedFraction: Double { used.fraction(of: total) ?? 0 }
    /// Free space below this earns the one alert row the daily window allows.
    public var isCritical: Bool { (available.fraction(of: total) ?? 1) < 0.10 }
}

/// One complete reading of the machine.
public struct SystemMetrics: Sendable {
    public var topology: CPUTopology
    public var cpu: CPULoad
    /// Nil when the kernel did not return page counts for this pass. Absent, not zero:
    /// substituting an all-zero page count renders "0%" and "0 B" as measurements.
    public var memory: MemoryUsage?
    /// Nil on a machine with no battery. Absent, not zero.
    public var battery: BatteryState?
    /// Nil on the very first tick, because throughput is a delta between two
    /// samples and there is no previous sample to subtract. Renders as
    /// "measuring…", never 0 MB/s.
    public var network: NetworkThroughput?
    /// Sampled every five minutes rather than every tick.
    public var disk: DiskCapacity?
    public var processes: ProcessSurvey

    public init(
        topology: CPUTopology,
        cpu: CPULoad,
        memory: MemoryUsage?,
        battery: BatteryState?,
        network: NetworkThroughput?,
        disk: DiskCapacity?,
        processes: ProcessSurvey
    ) {
        self.topology = topology
        self.cpu = cpu
        self.memory = memory
        self.battery = battery
        self.network = network
        self.disk = disk
        self.processes = processes
    }
}
