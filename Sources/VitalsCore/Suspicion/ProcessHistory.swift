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
    /// Member identities seen at the previous sample, so a group whose entire membership was
    /// replaced is not credited with the old members' history.
    ///
    /// Stored as the array the sampler produced rather than as a `Set`. Building a set per
    /// group per tick meant several hundred allocations a second for a check that, at typical
    /// group sizes, is faster as a short nested scan with an early exit.
    private var lastMembers: [String: [ProcessKey]] = [:]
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
            // Wholesale membership replacement means the name persisted but the processes behind
            // it did not. Judging the new processes on the old ones' history would be the
            // group-level equivalent of PID reuse.
            if let previous = lastMembers[group.groupID], !previous.isEmpty,
               Self.areDisjoint(previous, group.members) {
                series[group.groupID] = []
            }
            lastMembers[group.groupID] = group.members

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

    /// Records a pass that produced no usable machine condition.
    ///
    /// Every signal rests on correlating a group with the machine, so a pass with no
    /// machine reading cannot be recorded with an invented one. It is treated exactly like
    /// a sampling gap: nothing is appended, and the window stays incomplete - and therefore
    /// unjudged - until a full one has been rebuilt from real readings.
    public mutating func recordUnreadableMachine(uptime: Double) {
        gapEndedAtUptime = uptime
        lastSampleUptime = uptime
    }

    /// Samples inside the current observation window for one group.
    ///
    /// Returns a slice rather than a copy. On a busy Mac there are several hundred groups and
    /// this is asked for on every tick, so allocating a fresh 150-element array per group per
    /// pass was measurable idle CPU for no benefit. The series is append-only and ordered by
    /// uptime, so the window is always a suffix and finding its start is a scan from the end
    /// rather than a filter over the whole thing.
    public func windowSlice(for groupID: String, now uptime: Double) -> ArraySlice<GroupHistorySample> {
        guard let samples = series[groupID], !samples.isEmpty else { return [] }
        let cutoff = uptime - thresholds.windowDuration
        var start = samples.count
        while start > 0, samples[start - 1].uptime >= cutoff {
            start -= 1
        }
        return samples[start...]
    }

    /// Convenience for tests and callers that genuinely want a copy.
    public func window(for groupID: String, now uptime: Double) -> [GroupHistorySample] {
        Array(windowSlice(for: groupID, now: uptime))
    }

    /// Whether a full, hole-free window has been observed.
    ///
    /// Both conditions matter: enough elapsed coverage, and no gap inside it. The
    /// second is what makes hiding the window suppress labels rather than quietly
    /// judge a sparse series as if it were dense.
    public func windowState(for groupID: String, now uptime: Double) -> ObservationWindow {
        windowState(samples: windowSlice(for: groupID, now: uptime), now: uptime)
    }

    /// The same computation against already-fetched samples, so a caller that needs both the
    /// samples and their window state does not walk the series twice.
    public func windowState(
        samples: ArraySlice<GroupHistorySample>,
        now uptime: Double
    ) -> ObservationWindow {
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
        if let internalGap = Self.largestGap(in: samples), internalGap > thresholds.maximumGap {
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

    /// Whether two member lists share no process at all.
    ///
    /// Exact, not approximate: an identity guarantee on the highest-stakes feature in the
    /// product is not something to trade for speed. Groups are almost always tiny, so a nested
    /// scan with an early exit beats hashing; the set path exists only so a pathologically
    /// large group cannot turn this quadratic.
    static func areDisjoint(_ previous: [ProcessKey], _ current: [ProcessKey]) -> Bool {
        if previous.count > 32 || current.count > 32 {
            return Set(previous).isDisjoint(with: Set(current))
        }
        for key in current where previous.contains(key) {
            return false
        }
        return true
    }

    private static func largestGap(in samples: ArraySlice<GroupHistorySample>) -> Double? {
        guard samples.count > 1 else { return nil }
        var largest = 0.0
        var previous = samples.first!.uptime
        for sample in samples.dropFirst() {
            largest = max(largest, sample.uptime - previous)
            previous = sample.uptime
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
