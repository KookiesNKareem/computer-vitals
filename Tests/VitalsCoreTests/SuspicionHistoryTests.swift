import XCTest

@testable import VitalsCore

/// The ways measurement history can lie, and the rules that stop it.
///
/// Timers stop when the window is hidden, PIDs get reused, processes exit, and helper
/// groups gain and lose members. Every one of those can make a sparse or borrowed
/// series look like evidence, so each has an explicit rule and an explicit test.
final class SuspicionHistoryTests: XCTestCase {
    private let thresholds = SuspicionThresholds.standard

    /// The sample series of a genuine runaway, used as the thing that *should* be
    /// labelled so the suppression rules can be shown to override it.
    private func runawayTicks(count: Int) -> [SuspicionScenario.Tick] {
        let onset = count / 4
        return (0..<count).map { index in
            let active = index >= onset
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "node",
                        cpu: active ? 310 : 2,
                        footprint: .megabytes(630 + (active ? Double(index - onset) * 25 : 0)),
                        members: active ? 41 : 6
                    )
                ],
                machine: SuspicionScenario.machine(
                    cpu: active ? 92 : 12,
                    pressure: active ? .warning : .nominal,
                    swap: .megabytes(1_000 + (active ? Double(index - onset) * 8 : 0))
                ),
                interval: thresholds.sampleInterval
            )
        }
    }

    // MARK: - Too young

    /// A partially filled window after launch must produce nothing at all. The app has
    /// not been watching long enough to have an opinion.
    func testPartialWindowAfterLaunchProducesNoLabel() {
        var scenario = SuspicionScenario()
        // A third of a window of unambiguous runaway behaviour.
        scenario.ticks = Array(runawayTicks(count: thresholds.expectedSampleCount).prefix(50))
        let report = scenario.replay().report

        let verdict = report.verdict("node")
        XCTAssertFalse(verdict.hasLabel, "expected suppression, got \(verdict)")
        guard case let .suppressed(reason) = verdict else {
            return XCTFail("expected a suppressed verdict, got \(verdict)")
        }
        guard case let .tooYoung(observed, required) = reason else {
            return XCTFail("expected tooYoung, got \(reason)")
        }
        XCTAssertEqual(required, thresholds.windowDuration)
        XCTAssertLessThan(observed, required)
        XCTAssertFalse(report.window.isComplete)
    }

    func testFullWindowOfTheSameSeriesDoesProduceALabel() {
        var scenario = SuspicionScenario()
        scenario.ticks = runawayTicks(count: thresholds.expectedSampleCount)
        XCTAssertTrue(
            scenario.replay().report.verdict("node").isStrong,
            "the suppression tests are only meaningful if the underlying series would otherwise be labelled"
        )
    }

    // MARK: - Gaps

    /// Hiding the window mid-observation suspends the timers, leaving a hole. A hole
    /// means the window cannot be judged - not that it can be judged loosely.
    func testGapMidWindowSuppressesEveryLabel() {
        var scenario = SuspicionScenario()
        var ticks = runawayTicks(count: thresholds.expectedSampleCount)
        // An occlusion of well over the tolerance, two thirds of the way through.
        ticks[100].interval = thresholds.maximumGap + 40
        scenario.ticks = ticks

        let verdict = scenario.replay().report.verdict("node")
        XCTAssertFalse(verdict.hasLabel, "a window with a hole must produce no label, got \(verdict)")
        guard case .suppressed = verdict else {
            return XCTFail("expected suppression, got \(verdict)")
        }
    }

    /// A gap just inside the tolerance is ordinary timer jitter, not an occlusion.
    func testGapWithinToleranceDoesNotSuppress() {
        var scenario = SuspicionScenario()
        var ticks = runawayTicks(count: thresholds.expectedSampleCount)
        ticks[100].interval = thresholds.maximumGap - 2
        scenario.ticks = ticks
        XCTAssertTrue(scenario.replay().report.verdict("node").isStrong)
    }

    /// Recovery: labels stay suppressed until a *full* window has been rebuilt, then
    /// resume. Suppression is not permanent, and it is not brief either.
    func testLabelsStaySuppressedUntilAFullWindowIsRebuiltThenResume() {
        let full = thresholds.expectedSampleCount

        // A gap, then only half a window of new samples: still suppressed.
        var partialRecovery = SuspicionScenario()
        partialRecovery.ticks = runawayTicks(count: full)
        partialRecovery.ticks[full - 1].interval = thresholds.maximumGap + 60
        partialRecovery.ticks += Array(runawayTicks(count: full).suffix(full / 2))
        XCTAssertFalse(
            partialRecovery.replay().report.verdict("node").hasLabel,
            "half a window after a gap is still not a window"
        )

        // A gap, then a complete window of new samples: assessments resume.
        var fullRecovery = SuspicionScenario()
        fullRecovery.ticks = runawayTicks(count: full)
        fullRecovery.ticks[full - 1].interval = thresholds.maximumGap + 60
        fullRecovery.ticks += runawayTicks(count: full + 2)
        XCTAssertTrue(
            fullRecovery.replay().report.verdict("node").isStrong,
            "once a full window has been rebuilt, the model must be willing to speak again"
        )
    }

    /// Sampling that runs but is starved - far fewer samples across the same span -
    /// must also count as incomplete, not as a sparse-but-valid window.
    func testStarvedSamplingIsTreatedAsIncomplete() {
        var scenario = SuspicionScenario()
        // A full five minutes of coverage, but at 15 s intervals instead of 2 s.
        scenario.ticks = runawayTicks(count: 20).map { tick in
            var sparse = tick
            sparse.interval = 15
            return sparse
        }
        XCTAssertFalse(scenario.replay().report.verdict("node").hasLabel)
    }

    // MARK: - A pass with no machine reading

    /// The machine reading can fail: `host_statistics64` returns no page counts and there
    /// is no pressure or swap figure for that instant. Every signal correlates a group
    /// against the machine, so recording a fabricated nominal-and-zero condition would put
    /// evidence into the series that was never measured. It counts as a gap instead.
    func testAPassWithNoMachineReadingSuppressesEveryLabel() {
        let count = thresholds.expectedSampleCount
        let evaluator = SuspicionEvaluator(thresholds: thresholds)

        func replay(unreadableAt unreadable: Int?) -> SuspicionReport {
            var history = ProcessHistoryStore(thresholds: thresholds)
            var uptime = 5_000.0
            var report = SuspicionReport.empty
            for (index, tick) in runawayTicks(count: count).enumerated() {
                uptime += tick.interval
                let groups = tick.groups.map { spec in
                    ProcessGroup(
                        groupID: spec.groupID,
                        displayName: spec.displayName,
                        members: (0..<spec.memberCount).map {
                            ProcessKey(pid: Int32(1_000 + $0), startedAtUptime: 100)
                        },
                        cpuPercent: spec.cpuPercent,
                        footprint: spec.footprint,
                        footprintDelta: .zero,
                        growth: .steady
                    )
                }
                if index == unreadable {
                    history.recordUnreadableMachine(uptime: uptime)
                } else {
                    history.record(groups: groups, machine: tick.machine, uptime: uptime)
                }
                report = evaluator.evaluate(groups: groups, history: history, uptime: uptime)
            }
            return report
        }

        XCTAssertTrue(
            replay(unreadableAt: nil).verdict("node").isStrong,
            "the uninterrupted series is a genuine runaway, so the suppression has something to suppress"
        )

        let interrupted = replay(unreadableAt: count - 10)
        XCTAssertFalse(interrupted.window.isComplete)
        XCTAssertTrue(
            interrupted.labelledGroupIDs.isEmpty,
            "a window containing a pass the machine could not be read for cannot be judged"
        )
    }

    // MARK: - Process exit

    /// A group that is gone carries no label, and its history is dropped rather than
    /// left to age out and mislead a later evaluation.
    func testExitedGroupLosesItsSeriesAndItsLabel() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        let machine = SuspicionScenario.machine(cpu: 90, pressure: .warning)
        var uptime = 5_000.0

        let doomed = ProcessGroup(
            groupID: "doomed", displayName: "doomed", members: [ProcessKey(pid: 10, startedAtUptime: 1)],
            cpuPercent: 300, footprint: .gigabytes(2), footprintDelta: .zero, growth: .steady
        )
        for _ in 0..<thresholds.expectedSampleCount {
            uptime += thresholds.sampleInterval
            history.record(groups: [doomed], machine: machine, uptime: uptime)
        }
        XCTAssertEqual(history.samples(for: "doomed").count, thresholds.maximumSamplesPerGroup)

        // It exits: the next pass no longer contains it.
        uptime += thresholds.sampleInterval
        history.record(groups: [], machine: machine, uptime: uptime)
        XCTAssertTrue(history.samples(for: "doomed").isEmpty, "an exited group's series must be dropped")
        XCTAssertEqual(history.trackedGroupCount, 0)
    }

    /// A same-named process appearing later must start from nothing rather than
    /// resurrect the dead group's evidence.
    func testSameNamedGroupReappearingStartsFromNothing() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        let machine = SuspicionScenario.machine(cpu: 90, pressure: .warning)
        var uptime = 5_000.0

        func heavyGroup(pid: Int32, startedAt: Double) -> ProcessGroup {
            ProcessGroup(
                groupID: "worker", displayName: "worker",
                members: [ProcessKey(pid: pid, startedAtUptime: startedAt)],
                cpuPercent: 300, footprint: .gigabytes(2), footprintDelta: .zero, growth: .steady
            )
        }

        for _ in 0..<thresholds.expectedSampleCount {
            uptime += thresholds.sampleInterval
            history.record(groups: [heavyGroup(pid: 10, startedAt: 1)], machine: machine, uptime: uptime)
        }
        uptime += thresholds.sampleInterval
        history.record(groups: [], machine: machine, uptime: uptime)

        // A brand-new process under the same name.
        uptime += thresholds.sampleInterval
        history.record(groups: [heavyGroup(pid: 999, startedAt: uptime)], machine: machine, uptime: uptime)

        XCTAssertEqual(
            history.samples(for: "worker").count, 1,
            "a reappearing name must start an empty series, not inherit the old one"
        )
        let verdict = SuspicionEvaluator(thresholds: thresholds)
            .evaluate(
                groups: [heavyGroup(pid: 999, startedAt: uptime)], history: history, uptime: uptime
            )
            .verdict("worker")
        XCTAssertFalse(verdict.hasLabel, "one sample of history cannot support a verdict")
    }

    /// The group-level equivalent of PID reuse: the name persisted but every process
    /// behind it was replaced, so the old processes' history says nothing about the new
    /// ones.
    func testWholesaleMembershipReplacementResetsTheSeries() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        let machine = SuspicionScenario.machine(cpu: 90, pressure: .warning)
        var uptime = 5_000.0

        func group(pids: [Int32], startedAt: Double) -> ProcessGroup {
            ProcessGroup(
                groupID: "helpers", displayName: "helpers",
                members: pids.map { ProcessKey(pid: $0, startedAtUptime: startedAt) },
                cpuPercent: 300, footprint: .gigabytes(2), footprintDelta: .zero, growth: .steady
            )
        }

        for _ in 0..<120 {
            uptime += thresholds.sampleInterval
            history.record(groups: [group(pids: [1, 2, 3], startedAt: 1)], machine: machine, uptime: uptime)
        }
        XCTAssertEqual(history.samples(for: "helpers").count, 120)

        // Every member replaced at once.
        uptime += thresholds.sampleInterval
        history.record(groups: [group(pids: [7, 8, 9], startedAt: uptime)], machine: machine, uptime: uptime)
        XCTAssertEqual(
            history.samples(for: "helpers").count, 1,
            "a completely new set of processes must not inherit the previous set's evidence"
        )
    }

    /// Partial membership change is normal churn and must *not* reset the series -
    /// otherwise a browser opening one tab would erase five minutes of observation.
    func testPartialMembershipChangeKeepsTheSeries() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        let machine = SuspicionScenario.machine()
        var uptime = 5_000.0

        func group(pids: [Int32]) -> ProcessGroup {
            ProcessGroup(
                groupID: "helpers", displayName: "helpers",
                members: pids.map { ProcessKey(pid: $0, startedAtUptime: 1) },
                cpuPercent: 10, footprint: .gigabytes(1), footprintDelta: .zero, growth: .steady
            )
        }

        for _ in 0..<50 {
            uptime += thresholds.sampleInterval
            history.record(groups: [group(pids: [1, 2, 3])], machine: machine, uptime: uptime)
        }
        uptime += thresholds.sampleInterval
        history.record(groups: [group(pids: [2, 3, 4, 5])], machine: machine, uptime: uptime)

        XCTAssertEqual(history.samples(for: "helpers").count, 51)
    }

    /// Helper count travels with every sample, so a group that grows by adding members
    /// registers that growth.
    func testMemberCountIsRecordedPerSample() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        var uptime = 5_000.0
        for count in [6, 12, 24, 41] {
            uptime += thresholds.sampleInterval
            history.record(
                groups: [
                    ProcessGroup(
                        groupID: "node", displayName: "node",
                        members: (0..<count).map { ProcessKey(pid: Int32(100 + $0), startedAtUptime: 1) },
                        cpuPercent: 50, footprint: .megabytes(Double(count) * 105),
                        footprintDelta: .zero, growth: .growing
                    )
                ],
                machine: SuspicionScenario.machine(),
                uptime: uptime
            )
        }
        XCTAssertEqual(history.samples(for: "node").map(\.memberCount), [6, 12, 24, 41])
    }

    // MARK: - Bounds and lifetime

    /// History is bounded and lives only in memory. Nothing about processes is ever
    /// written to disk.
    func testHistoryIsBoundedToTheConfiguredSampleCount() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        var uptime = 5_000.0
        for _ in 0..<(thresholds.maximumSamplesPerGroup * 3) {
            uptime += thresholds.sampleInterval
            history.record(
                groups: [
                    ProcessGroup(
                        groupID: "g", displayName: "g", members: [ProcessKey(pid: 1, startedAtUptime: 1)],
                        cpuPercent: 1, footprint: .megabytes(10), footprintDelta: .zero, growth: .steady
                    )
                ],
                machine: SuspicionScenario.machine(),
                uptime: uptime
            )
        }
        XCTAssertEqual(history.samples(for: "g").count, thresholds.maximumSamplesPerGroup)
    }

    func testResetDropsEverything() {
        var history = ProcessHistoryStore(thresholds: thresholds)
        history.record(
            groups: [
                ProcessGroup(
                    groupID: "g", displayName: "g", members: [ProcessKey(pid: 1, startedAtUptime: 1)],
                    cpuPercent: 1, footprint: .megabytes(10), footprintDelta: .zero, growth: .steady
                )
            ],
            machine: SuspicionScenario.machine(),
            uptime: 5_000
        )
        history.reset()
        XCTAssertEqual(history.trackedGroupCount, 0)
        XCTAssertTrue(history.samples(for: "g").isEmpty)
    }

    /// The observation window shown beside a verdict must describe what was actually
    /// observed.
    func testObservationWindowDescribesWhatWasObserved() throws {
        var scenario = SuspicionScenario()
        scenario.ticks = runawayTicks(count: thresholds.expectedSampleCount)
        let window = try XCTUnwrap(scenario.replay().report.verdict("node").window)

        XCTAssertTrue(window.isComplete)
        XCTAssertEqual(window.expectedSampleCount, thresholds.expectedSampleCount)
        XCTAssertEqual(window.duration, thresholds.windowDuration, accuracy: thresholds.sampleInterval * 2)
        XCTAssertTrue(window.description.contains("complete"))
        XCTAssertTrue(window.description.contains("5m"))
    }
}
