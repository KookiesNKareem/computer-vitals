import Foundation

/// Turns two consecutive process readings into named groups with CPU
/// percentages and footprint deltas.
///
/// Pure arithmetic on values, so every rule here - rollup sums, the growth-delta
/// sign, membership growth, PID-reuse safety - is tested without touching a live
/// machine.
public struct ProcessGrouper: Sendable {
    /// Whether helper processes roll up under one name.
    ///
    /// On by default. Ungrouped, a browser's twenty web-content processes occupy
    /// twenty rows of a few hundred megabytes each and their multi-gigabyte total is
    /// invisible.
    public var rollUpHelpers: Bool

    /// The most one process may report, as a share of one core.
    ///
    /// A process cannot use more CPU than the machine has, so `CPUTopology.perProcessCeiling`
    /// is the real limit. It matters on the lifetime-average path below, where a process a few
    /// tens of milliseconds old with a multithreaded start-up would otherwise report thousands
    /// of percent, lead the CPU-sorted list, and become its own first suspicion sample.
    public var perProcessCPUCeiling: Double

    public init(
        rollUpHelpers: Bool = true,
        perProcessCPUCeiling: Double = Double(ProcessInfo.processInfo.activeProcessorCount) * 100
    ) {
        self.rollUpHelpers = rollUpHelpers
        self.perProcessCPUCeiling = perProcessCPUCeiling
    }

    /// A previous reading, reduced to just what the delta arithmetic needs.
    public struct Baseline: Sendable {
        /// CPU seconds per process, keyed so a reused PID cannot inherit them.
        let cpuSecondsByKey: [ProcessKey: Double]
        /// Footprint per *group*, so a group that grows by adding members registers
        /// that growth even when every individual member stays flat.
        let footprintByGroup: [String: ByteCount]
        let uptime: Double

        public init(reading: ProcessSampler.Reading, grouper: ProcessGrouper) {
            var cpu: [ProcessKey: Double] = [:]
            var footprints: [String: ByteCount] = [:]
            for sample in reading.samples {
                cpu[sample.key] = sample.cpuSeconds
                let id = grouper.groupID(for: sample.executableName)
                footprints[id, default: .zero] = footprints[id, default: .zero] + sample.footprint
            }
            cpuSecondsByKey = cpu
            footprintByGroup = footprints
            uptime = reading.uptime
        }
    }

    /// Builds the survey. `baseline` is nil on the very first pass, in which case
    /// CPU is each process's lifetime average and no growth is claimed.
    public func survey(current: ProcessSampler.Reading, baseline: Baseline?) -> ProcessSurvey {
        let elapsed = baseline.map { current.uptime - $0.uptime } ?? 0

        struct Accumulator {
            var displayName = ""
            var members: [ProcessKey] = []
            var cpuPercent: Double = 0
            var footprint = ByteCount.zero
        }
        var accumulators: [String: Accumulator] = [:]

        for sample in current.samples {
            let id = groupID(for: sample.executableName)
            var accumulator = accumulators[id] ?? Accumulator()
            if accumulator.displayName.isEmpty {
                accumulator.displayName = Self.displayName(for: sample.executableName)
            }
            accumulator.members.append(sample.key)
            accumulator.footprint = accumulator.footprint + sample.footprint
            accumulator.cpuPercent += cpuPercent(for: sample, baseline: baseline, elapsed: elapsed, now: current.uptime)
            accumulators[id] = accumulator
        }

        let groups = accumulators.map { id, accumulator -> ProcessGroup in
            // Group-level delta: comparing group totals is what makes a group that
            // grew from six helpers to forty register as growth.
            let previousFootprint = baseline?.footprintByGroup[id]
            let delta = previousFootprint.map { accumulator.footprint - $0 } ?? .zero
            return ProcessGroup(
                groupID: id,
                displayName: accumulator.displayName,
                members: accumulator.members,
                cpuPercent: accumulator.cpuPercent,
                footprint: accumulator.footprint,
                footprintDelta: delta,
                growth: previousFootprint == nil ? .steady : GrowthMarker.from(delta: delta)
            )
        }

        return ProcessSurvey(
            groups: groups,
            totalProcessCount: current.totalProcessCount,
            unreadableProcessCount: current.unreadableProcessCount
        )
    }

    /// Share of ONE core, so a group spread over several cores legitimately
    /// exceeds 100%.
    private func cpuPercent(
        for sample: ProcessSample,
        baseline: Baseline?,
        elapsed: Double,
        now: Double
    ) -> Double {
        if let previousCPU = baseline?.cpuSecondsByKey[sample.key], elapsed > 0 {
            // A counter that went backwards means the key was matched against a
            // different process, which should be impossible given the start time is
            // part of the key. Report nothing rather than a negative percentage.
            guard sample.cpuSeconds >= previousCPU else { return 0 }
            return (sample.cpuSeconds - previousCPU) / elapsed * 100
        }
        // No previous sample for this process: it started since the last pass, so its
        // lifetime average is the only honest figure available.
        let age = now - sample.key.startedAtUptime
        guard age > 0.05 else { return 0 }
        return min(sample.cpuSeconds / age * 100, perProcessCPUCeiling)
    }

    // MARK: - Grouping

    /// Stable identity for a group across samples.
    func groupID(for executableName: String) -> String {
        guard rollUpHelpers else { return "exe:" + executableName }
        if let known = Self.helperFamilies.first(where: { executableName.hasPrefix($0.executablePrefix) }) {
            return "family:" + known.id
        }
        return "exe:" + executableName
    }

    /// A known family of helper processes that belong together.
    ///
    /// The list only names first-party helper suites whose executable names are
    /// stable and unhelpful on their own. Anything not listed groups by its own
    /// executable name, which is the safe default.
    struct HelperFamily: Sendable {
        let id: String
        let executablePrefix: String
        let displayName: String
    }

    static let helperFamilies: [HelperFamily] = [
        .init(id: "webkit-content", executablePrefix: "com.apple.WebKit.WebContent", displayName: "Safari web content"),
        .init(id: "webkit-networking", executablePrefix: "com.apple.WebKit.Networking", displayName: "Safari networking"),
        .init(id: "webkit-gpu", executablePrefix: "com.apple.WebKit.GPU", displayName: "Safari GPU"),
        .init(id: "virtualization", executablePrefix: "com.apple.Virtualization", displayName: "Virtual machine"),
        .init(id: "chrome-helper", executablePrefix: "Google Chrome Helper", displayName: "Chrome helper"),
    ]

    /// The name a user should see. Reverse-DNS executable names are turned into
    /// something readable; everything else is shown as-is.
    static func displayName(for executableName: String) -> String {
        if let known = helperFamilies.first(where: { executableName.hasPrefix($0.executablePrefix) }) {
            return known.displayName
        }
        guard executableName.contains("."), executableName.hasPrefix("com.") || executableName.hasPrefix("org.") else {
            return executableName
        }
        // "com.apple.WebKit.GPU" reads better as "WebKit GPU" than as itself.
        let components = executableName.split(separator: ".").dropFirst(2)
        let readable = components.joined(separator: " ")
        return readable.isEmpty ? executableName : readable
    }
}
