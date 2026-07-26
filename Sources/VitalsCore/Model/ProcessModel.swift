import Foundation

/// Identity of a running process.
///
/// macOS reuses PIDs. A new process that inherits a dead PID must not inherit
/// its measurement history, so identity is the *pair* of PID and start time. A
/// start-time change is a different process, full stop.
public struct ProcessKey: Hashable, Sendable {
    public let pid: Int32
    /// Start time in seconds since boot, from `ri_proc_start_abstime` converted
    /// through the host timebase. Seconds since boot rather than a wall-clock
    /// `Date` because it is immune to clock adjustments.
    public let startedAtUptime: Double

    public init(pid: Int32, startedAtUptime: Double) {
        self.pid = pid
        // Quantised to milliseconds so a re-read of the same process produces an
        // identical key even if the timebase conversion rounds differently.
        self.startedAtUptime = (startedAtUptime * 1000).rounded() / 1000
    }
}

/// One process as read from libproc in a single sample.
public struct ProcessSample: Sendable, Identifiable {
    public let key: ProcessKey
    /// Executable name only. Command lines, arguments, document names, window
    /// titles, and URLs are never read - they are not needed to answer "what is
    /// using this Mac" and they are the sensitive part.
    public let executableName: String
    /// Cumulative user + system CPU time consumed since the process started.
    /// CPU percentage is a delta between two of these.
    public let cpuSeconds: Double
    /// `ri_phys_footprint`: live physical memory, the Activity Monitor Memory column.
    public let footprint: ByteCount

    public var id: ProcessKey { key }

    public init(key: ProcessKey, executableName: String, cpuSeconds: Double, footprint: ByteCount) {
        self.key = key
        self.executableName = executableName
        self.cpuSeconds = cpuSeconds
        self.footprint = footprint
    }
}

/// Whether a footprint moved since the previous sample. This is the earliest
/// visible sign of a runaway, and it is free because the app already holds two
/// samples in order to compute CPU.
public enum GrowthMarker: Sendable, Equatable {
    case growing
    case shrinking
    case steady

    /// A footprint has to move by more than this to count as movement rather
    /// than ordinary allocator noise.
    static let threshold = ByteCount.megabytes(8)

    static func from(delta: ByteCount) -> GrowthMarker {
        if delta > threshold { return .growing }
        if delta < ByteCount.zero - threshold { return .shrinking }
        return .steady
    }

    /// Text alternative, so growth is never conveyed by colour or arrow alone.
    public var accessibilityDescription: String {
        switch self {
        case .growing: "growing"
        case .shrinking: "shrinking"
        case .steady: "steady"
        }
    }
}

/// A named set of processes evaluated as one thing.
///
/// The single largest memory consumer on a typical Mac is a browser's web
/// content, spread across dozens of processes. No per-PID list of any length
/// reveals that, which is why rollup exists and why signals are computed on the
/// summed group rather than per process.
public struct ProcessGroup: Sendable, Identifiable {
    /// Stable identity across samples, derived from the executable name.
    public let groupID: String
    /// What the user sees.
    public let displayName: String
    public let members: [ProcessKey]
    /// Summed across members, as share of ONE core. May exceed 100.
    public let cpuPercent: Double
    /// Summed physical footprint.
    public let footprint: ByteCount
    /// Change in footprint since the previous sample.
    public let footprintDelta: ByteCount
    public let growth: GrowthMarker
    public var suspicion: Suspicion

    public var id: String { groupID }
    public var memberCount: Int { members.count }

    public init(
        groupID: String,
        displayName: String,
        members: [ProcessKey],
        cpuPercent: Double,
        footprint: ByteCount,
        footprintDelta: ByteCount,
        growth: GrowthMarker,
        suspicion: Suspicion = .none
    ) {
        self.groupID = groupID
        self.displayName = displayName
        self.members = members
        self.cpuPercent = cpuPercent
        self.footprint = footprint
        self.footprintDelta = footprintDelta
        self.growth = growth
        self.suspicion = suspicion
    }

    /// "node ×41", or just "node" for a single process.
    public var titleWithCount: String {
        memberCount > 1 ? "\(displayName) ×\(memberCount)" : displayName
    }
}

/// The result of one process sampling pass.
public struct ProcessSurvey: Sendable {
    public var groups: [ProcessGroup]
    /// Processes visible to `proc_listpids`.
    public let totalProcessCount: Int
    /// Processes whose CPU and memory this app is not permitted to read.
    ///
    /// `proc_pid_rusage` returns EPERM for processes owned by another user, and
    /// Computer Vitals refuses to install a privileged helper or ask for an
    /// admin password to get around that. The count is carried here rather than
    /// dropped, so a process list built from this model is never mistaken for a
    /// complete account of the machine. Its only reader is the dormant diagnostics
    /// view, so the shipped app does not display it today.
    public let unreadableProcessCount: Int

    public init(groups: [ProcessGroup], totalProcessCount: Int, unreadableProcessCount: Int) {
        self.groups = groups
        self.totalProcessCount = totalProcessCount
        self.unreadableProcessCount = unreadableProcessCount
    }

    public static let empty = ProcessSurvey(groups: [], totalProcessCount: 0, unreadableProcessCount: 0)

    public var readableProcessCount: Int { totalProcessCount - unreadableProcessCount }

    public func sorted(by order: ProcessSortOrder) -> [ProcessGroup] {
        switch order {
        case .cpu:
            groups.sorted { ($0.cpuPercent, $0.footprint.bytes) > ($1.cpuPercent, $1.footprint.bytes) }
        case .memory:
            groups.sorted { ($0.footprint.bytes, $0.cpuPercent) > ($1.footprint.bytes, $1.cpuPercent) }
        }
    }
}

/// CPU and memory are separate questions with separate answers: on a typical
/// Mac the largest memory consumer uses no measurable CPU and would never
/// appear in a CPU-sorted list at all.
public enum ProcessSortOrder: String, CaseIterable, Sendable {
    case cpu
    case memory

    public var label: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        }
    }

    public var columnHeading: String {
        switch self {
        case .cpu: "By CPU"
        case .memory: "By memory footprint"
        }
    }
}
