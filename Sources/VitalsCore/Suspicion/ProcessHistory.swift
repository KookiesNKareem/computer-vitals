import Foundation

/// One group's measurements at one instant, plus the machine's condition at that
/// same instant.
///
/// The machine snapshot travels with the group sample because correlation is the
/// whole point: "this group grew" is not a signal, but "this group grew while the
/// machine's memory situation worsened" is.
public struct GroupHistorySample: Sendable, Equatable {
    /// Seconds since boot. Monotonic, so a wall-clock adjustment cannot fabricate or
    /// erase a gap.
    public let uptime: Double
    public let cpuPercent: Double
    public let footprint: ByteCount
    /// Recorded per sample so a group growing from six helpers to forty registers as
    /// growth even when every individual member stays small.
    public let memberCount: Int
    public let machine: MachineConditionSample

    public init(
        uptime: Double,
        cpuPercent: Double,
        footprint: ByteCount,
        memberCount: Int,
        machine: MachineConditionSample
    ) {
        self.uptime = uptime
        self.cpuPercent = cpuPercent
        self.footprint = footprint
        self.memberCount = memberCount
        self.machine = machine
    }
}

/// The machine's condition at one instant.
public struct MachineConditionSample: Sendable, Equatable {
    public let cpuBusyPercent: Double
    public let pressure: MemoryPressure
    public let swapUsed: ByteCount

    public init(cpuBusyPercent: Double, pressure: MemoryPressure, swapUsed: ByteCount) {
        self.cpuBusyPercent = cpuBusyPercent
        self.pressure = pressure
        self.swapUsed = swapUsed
    }

    /// Whether the machine is measurably worse than nominal.
    public func isDegraded(thresholds: SuspicionThresholds) -> Bool {
        cpuBusyPercent >= thresholds.machineBusyPercent || pressure > .nominal
    }
}

/// Bounded, in-memory measurement history per process group.
///
/// Never persisted. The app holds at most a few minutes of numbers, discards them on
/// quit, and writes nothing about processes to disk. This is also where the three
/// ways history lies are handled:
///
/// - **PID reuse**: identity is `(pid, start time)`, so a new process inheriting a
///   dead PID starts an empty series rather than adopting one.
/// - **Process exit**: a group that disappears has its series dropped immediately
///   rather than left to age out and mislead a later evaluation.
/// - **Sampling gaps**: a gap longer than the tolerance marks the window incomplete,
///   which suppresses every label until a full window has been rebuilt.
public struct ProcessHistoryStore: Sendable {
    public private(set) var thresholds: SuspicionThresholds
    private var series: [String: [GroupHistorySample]] = [:]
    /// Member identities seen at the previous sample, so a group whose entire
    /// membership was replaced is not credited with the old members' history.
    private var lastMembers: [String: Set<ProcessKey>] = [:]
    private var lastSampleUptime: Double?
    /// Uptime of the most recent gap. Everything before it is unusable, so the window
    /// stays incomplete until enough new samples accumulate past it.
    private var gapEndedAtUptime: Double?

    public init(thresholds: SuspicionThresholds = .standard) {
        self.thresholds = thresholds
    }

    public var trackedGroupCount: Int { series.count }

    public func samples(for groupID: String) -> [GroupHistorySample] {
        series[groupID] ?? []
    }

    /// Records one sampling pass.
    ///
    /// - Parameter uptime: seconds since boot for this pass.
    public mutating func record(
        groups: [ProcessGroup],
        machine: MachineConditionSample,
        uptime: Double
    ) {
        if let lastSampleUptime, uptime - lastSampleUptime > thresholds.maximumGap {
            // The timers were suspended, the machine slept, or sampling was starved. Every
            // series now has a hole, so nothing before this point may be reasoned about.
            gapEndedAtUptime = uptime
        }
        lastSampleUptime = uptime

        let presentIDs = Set(groups.map(\.groupID))

        // A group that is gone carries no label and its history is dropped, so it
        // cannot resurrect when a same-named process appears later.
        for groupID in series.keys where !presentIDs.contains(groupID) {
            series.removeValue(forKey: groupID)
            lastMembers.removeValue(forKey: groupID)
        }

        for group in groups {
            let members = Set(group.members)
            // Wholesale membership replacement means the name persisted but the processes
            // behind it did not. Judging the new processes on the old ones' history would be
            // the group-level equivalent of PID reuse.
            if let previous = lastMembers[group.groupID], previous.isDisjoint(with: members), !previous.isEmpty {
                series[group.groupID] = []
            }
            lastMembers[group.groupID] = members

            var samples = series[group.groupID] ?? []
            samples.append(
                GroupHistorySample(
                    uptime: uptime,
                    cpuPercent: group.cpuPercent,
                    footprint: group.footprint,
                    memberCount: group.memberCount,
                    machine: machine
                )
            )
            if samples.count > thresholds.maximumSamplesPerGroup {
                samples.removeFirst(samples.count - thresholds.maximumSamplesPerGroup)
            }
            series[group.groupID] = samples
        }
    }

    /// Samples inside the current observation window for one group.
    public func window(for groupID: String, now uptime: Double) -> [GroupHistorySample] {
        let cutoff = uptime - thresholds.windowDuration
        return (series[groupID] ?? []).filter { $0.uptime >= cutoff }
    }

    /// Whether a full, hole-free window has been observed.
    ///
    /// Both conditions matter: enough elapsed coverage, and no gap inside it. The
    /// second is what makes hiding the window suppress labels rather than quietly
    /// judge a sparse series as if it were dense.
    public func windowState(for groupID: String, now uptime: Double) -> ObservationWindow {
        let samples = window(for: groupID, now: uptime)
        let observed = samples.count > 1 ? (samples.last!.uptime - samples.first!.uptime) : 0
        let expected = thresholds.expectedSampleCount

        var complete = true
        // A gap anywhere in the window - including one recorded globally - invalidates it.
        if let gapEndedAtUptime, gapEndedAtUptime > uptime - thresholds.windowDuration {
            complete = false
        }
        if observed < thresholds.windowDuration - thresholds.sampleInterval {
            complete = false
        }
        if let internalGap = largestGap(in: samples), internalGap > thresholds.maximumGap {
            complete = false
        }
        // A dense window should be near its expected sample count. Materially fewer
        // samples across the same span means sampling was starved.
        if samples.count < Int(Double(expected) * 0.75) {
            complete = false
        }

        // Coverage, not span. 150 samples two seconds apart span 298 s from first to
        // last, but each sample stands for the interval it was taken over, so the window
        // genuinely covers 300 s. Reporting the span would understate the observation by
        // one interval and read as "4m 58s" for a complete five-minute window.
        let coverage = samples.isEmpty ? 0 : observed + thresholds.sampleInterval

        return ObservationWindow(
            duration: coverage,
            sampleCount: samples.count,
            expectedSampleCount: expected,
            isComplete: complete
        )
    }

    private func largestGap(in samples: [GroupHistorySample]) -> Double? {
        guard samples.count > 1 else { return nil }
        var largest = 0.0
        for index in 1..<samples.count {
            largest = max(largest, samples[index].uptime - samples[index - 1].uptime)
        }
        return largest
    }

    /// Drops everything. Used when grouping changes, because a series measured under
    /// one grouping scheme says nothing about another.
    public mutating func reset() {
        series.removeAll()
        lastMembers.removeAll()
        lastSampleUptime = nil
        gapEndedAtUptime = nil
    }
}
