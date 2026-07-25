import Foundation

@testable import VitalsCore

/// A replayable sample series, driven by a synthetic clock so windows and gaps are
/// exact rather than approximate.
///
/// The suspicion model reasons about a five-minute window of two-second samples. A
/// test that waited for real time could not pin "79% of the window does not fire but
/// 80% does", so uptime is supplied rather than read.
struct SuspicionScenario {
    struct GroupTick {
        var groupID: String
        var displayName: String
        var cpuPercent: Double
        var footprint: ByteCount
        var memberCount: Int
    }

    struct Tick {
        var groups: [GroupTick]
        var machine: MachineConditionSample
        /// Seconds since the previous tick. Anything over the gap tolerance invalidates
        /// the window, which is how occlusion is simulated.
        var interval: TimeInterval
    }

    var thresholds: SuspicionThresholds = .standard
    var ticks: [Tick] = []
    /// Uptime the replay starts at. Non-zero so nothing accidentally depends on
    /// process start being at zero.
    var startUptime: Double = 5_000

    /// Replays the whole series and returns the final report plus the groups as they
    /// stood at the last tick.
    func replay() -> (report: SuspicionReport, groups: [ProcessGroup], history: ProcessHistoryStore) {
        var history = ProcessHistoryStore(thresholds: thresholds)
        let evaluator = SuspicionEvaluator(thresholds: thresholds)
        var uptime = startUptime
        var lastGroups: [ProcessGroup] = []
        var report = SuspicionReport.empty
        var previousFootprints: [String: ByteCount] = [:]

        for tick in ticks {
            uptime += tick.interval
            let groups = tick.groups.map { group -> ProcessGroup in
                let previous = previousFootprints[group.groupID]
                let delta = previous.map { group.footprint - $0 } ?? .zero
                return ProcessGroup(
                    groupID: group.groupID,
                    displayName: group.displayName,
                    members: (0..<group.memberCount).map {
                        // Distinct, stable identities per group so membership can be reasoned about.
                        ProcessKey(
                            pid: Int32(abs(group.groupID.hashValue % 10_000) + $0),
                            startedAtUptime: 100
                        )
                    },
                    cpuPercent: group.cpuPercent,
                    footprint: group.footprint,
                    footprintDelta: delta,
                    growth: previous == nil ? .steady : GrowthMarker.from(delta: delta)
                )
            }
            for group in tick.groups { previousFootprints[group.groupID] = group.footprint }

            history.record(groups: groups, machine: tick.machine, uptime: uptime)
            report = evaluator.evaluate(groups: groups, history: history, uptime: uptime)
            lastGroups = groups
        }
        return (report, lastGroups, history)
    }

    // MARK: - Builders

    static func machine(
        cpu: Double = 15,
        pressure: MemoryPressure = .nominal,
        swap: ByteCount = .gigabytes(1)
    ) -> MachineConditionSample {
        MachineConditionSample(cpuBusyPercent: cpu, pressure: pressure, swapUsed: swap)
    }

    static func group(
        _ id: String,
        cpu: Double = 0,
        footprint: ByteCount = .megabytes(100),
        members: Int = 1
    ) -> GroupTick {
        GroupTick(
            groupID: id, displayName: id, cpuPercent: cpu, footprint: footprint, memberCount: members
        )
    }

    /// A full, hole-free window of identical ticks. The common starting point: most
    /// scenarios are this with one dimension varied.
    static func steadyWindow(
        thresholds: SuspicionThresholds = .standard,
        groups: [GroupTick],
        machine: MachineConditionSample = SuspicionScenario.machine(),
        samples: Int? = nil
    ) -> SuspicionScenario {
        var scenario = SuspicionScenario(thresholds: thresholds)
        let count = samples ?? thresholds.expectedSampleCount
        scenario.ticks = (0..<count).map { _ in
            Tick(groups: groups, machine: machine, interval: thresholds.sampleInterval)
        }
        return scenario
    }
}

extension SuspicionReport {
    func verdict(_ groupID: String) -> Suspicion {
        verdicts[groupID] ?? .none
    }

    func signals(_ groupID: String) -> Set<SuspicionSignal> {
        Set(verdict(groupID).reasons.map(\.signal))
    }

    var strongGroupIDs: Set<String> {
        Set(verdicts.filter { $0.value.isStrong }.keys)
    }

    var labelledGroupIDs: Set<String> {
        Set(verdicts.filter { $0.value.hasLabel }.keys)
    }
}
