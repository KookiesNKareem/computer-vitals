import XCTest

@testable import VitalsCore

/// What it takes to earn each level, and the gate between them.
final class SuspicionLevelTests: XCTestCase {
    private let thresholds = SuspicionThresholds.standard

    /// A runaway: several signals while the machine is measurably worse.
    private func runawayScenario(machineDegrades: Bool) -> SuspicionScenario {
        let total = thresholds.expectedSampleCount
        let onset = total / 4
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            let active = index >= onset
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "node",
                        cpu: active ? 310 : 2,
                        footprint: .megabytes(630 + (active ? Double(index - onset) * 25 : 0)),
                        members: active ? 41 : 6
                    ),
                    SuspicionScenario.group("idle", cpu: 0, footprint: .megabytes(60)),
                ],
                machine: SuspicionScenario.machine(
                    cpu: machineDegrades && active ? 92 : 12,
                    pressure: machineDegrades && active ? .warning : .nominal,
                    swap: .megabytes(1_000 + (machineDegrades && active ? Double(index - onset) * 8 : 0))
                ),
                interval: thresholds.sampleInterval
            )
        }
        return scenario
    }

    func testStrongSuspicionNeedsTwoSignalsAndADegradedMachine() {
        let report = runawayScenario(machineDegrades: true).replay().report
        let verdict = report.verdict("node")

        XCTAssertTrue(verdict.isStrong, "expected a strong label, got \(verdict)")
        XCTAssertGreaterThanOrEqual(verdict.reasons.count, 2)
        XCTAssertTrue(report.machineDegraded)
        XCTAssertEqual(verdict.label, "Strong suspicion")
        XCTAssertEqual(verdict.window?.isComplete, true)
    }

    /// The gate: the same group behaviour, but the machine is fine. Two signals are not
    /// enough on their own.
    func testTwoSignalsWithNominalMachineHealthIsOnlyWorthChecking() {
        let report = runawayScenario(machineDegrades: false).replay().report
        let verdict = report.verdict("node")

        XCTAssertFalse(
            verdict.isStrong,
            "a strong label must never fire while machine health is nominal, got \(verdict)"
        )
        if verdict.hasLabel {
            XCTAssertEqual(verdict.label, "Worth checking")
        }
        XCTAssertFalse(report.machineDegraded)
    }

    func testExactlyOneSignalIsWorthCheckingNeverStrong() {
        // Sustained CPU and nothing else: no growth, no onset (busy from the first
        // sample), and not top of two lists because nothing is growing.
        let scenario = SuspicionScenario.steadyWindow(
            groups: [SuspicionScenario.group("render", cpu: 250, footprint: .megabytes(400))],
            machine: SuspicionScenario.machine(cpu: 95)
        )
        let verdict = scenario.replay().report.verdict("render")

        XCTAssertEqual(
            verdict.reasons.count, 1,
            "expected exactly one signal, got \(verdict.reasons.map(\.signal.code))"
        )
        XCTAssertEqual(verdict.label, "Worth checking")
        XCTAssertFalse(verdict.isStrong, "one signal must never reach strong, even on a busy machine")
    }

    func testNothingFiringProducesNoLabelAtAll() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [SuspicionScenario.group("calm", cpu: 4, footprint: .megabytes(300))]
        )
        let report = scenario.replay().report
        XCTAssertEqual(report.verdict("calm"), Suspicion.none)
        XCTAssertNil(report.verdict("calm").label)
        XCTAssertTrue(report.verdicts.isEmpty, "unlabelled groups must not clutter the verdict set")
    }

    /// The daily window shows one banner, so a strong verdict must outrank a weaker one.
    func testHeadlinePrefersTheStrongestVerdict() {
        let total = thresholds.expectedSampleCount
        let onset = total / 4
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            let active = index >= onset
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "runaway",
                        cpu: active ? 310 : 2,
                        footprint: .megabytes(630 + (active ? Double(index - onset) * 25 : 0)),
                        members: active ? 41 : 6
                    ),
                    // A symptom rather than a candidate: busy because the machine is
                    // struggling, one signal at most.
                    SuspicionScenario.group("compositor-like", cpu: 250, footprint: .megabytes(560)),
                ],
                machine: SuspicionScenario.machine(
                    cpu: active ? 92 : 12,
                    pressure: active ? .warning : .nominal,
                    swap: .megabytes(1_000 + (active ? Double(index - onset) * 8 : 0))
                ),
                interval: thresholds.sampleInterval
            )
        }
        let (report, groups, _) = scenario.replay()

        XCTAssertEqual(report.headline(in: groups)?.groupID, "runaway")
        XCTAssertTrue(report.headline(in: groups)?.suspicion.isStrong ?? false)
        XCTAssertFalse(
            report.verdict("compositor-like").isStrong,
            "a group that rises because the machine is struggling is a symptom, not a candidate"
        )
    }

    /// The daily window shows one banner, so which group it names must be decided by the
    /// evidence rather than by dictionary iteration order. `verdicts` is rebuilt every
    /// tick, so an arbitrary pick let the banner flip between equally ranked groups while
    /// nothing underneath it had changed.
    func testHeadlineIsDeterministicWhenSeveralGroupsShareALevel() {
        let reasons = [SignalHit(signal: .sustainedCPU, detail: "measured")]
        var verdicts: [String: Suspicion] = [:]
        for name in ["zeta", "alpha", "mu", "kappa", "beta", "omega", "delta", "sigma"] {
            verdicts["exe:" + name] = .worthChecking(reasons: reasons, window: completeWindow)
        }
        let groups = verdicts.keys.map { Self.group(id: $0, name: String($0.dropFirst(4))) }

        XCTAssertEqual(report(verdicts).headline(in: groups)?.displayName, "alpha")

        // And a strong verdict still outranks every weaker one, whatever it is called.
        verdicts["exe:zulu"] = .strong(reasons: reasons, window: completeWindow)
        let withStrong = groups + [Self.group(id: "exe:zulu", name: "zulu")]
        XCTAssertEqual(report(verdicts).headline(in: withStrong)?.groupID, "exe:zulu")
        XCTAssertTrue(report(verdicts).headline(in: withStrong)?.suspicion.isStrong ?? false)
    }

    /// The daily banner and the diagnostics list must rank the same groups the same way.
    /// Group identity and display name disagree - `family:webkit-content` is "Safari web
    /// content ×12" - so ordering by identity in one surface and by name in the other made
    /// the two name different groups as the worst thing on the machine.
    func testTheBannerAndTheDiagnosticsListRankLabelledGroupsIdentically() {
        let reasons = [SignalHit(signal: .sustainedCPU, detail: "measured")]
        let verdicts: [String: Suspicion] = [
            "exe:node": .strong(reasons: reasons, window: completeWindow),
            "family:webkit-content": .strong(reasons: reasons, window: completeWindow),
            "exe:aardvark": .worthChecking(reasons: reasons, window: completeWindow),
        ]
        let groups = [
            Self.group(id: "exe:node", name: "node"),
            Self.group(id: "family:webkit-content", name: "Safari web content"),
            Self.group(id: "exe:aardvark", name: "aardvark"),
        ]
        let ordered = report(verdicts).labelled(in: groups)

        // Strong first, then by the name the user actually reads, and the weaker verdict
        // last however early its name sorts.
        XCTAssertEqual(ordered.map(\.displayName), ["Safari web content", "node", "aardvark"])
        XCTAssertEqual(report(verdicts).headline(in: groups), ordered.first)
    }

    private var completeWindow: ObservationWindow {
        ObservationWindow(duration: 300, sampleCount: 150, expectedSampleCount: 150, isComplete: true)
    }

    private func report(_ verdicts: [String: Suspicion]) -> SuspicionReport {
        SuspicionReport(
            verdicts: verdicts, cleared: [], window: completeWindow,
            machineDegraded: false, machineDegradedFor: nil
        )
    }

    private static func group(id: String, name: String) -> ProcessGroup {
        ProcessGroup(
            groupID: id,
            displayName: name,
            members: [ProcessKey(pid: 1, startedAtUptime: 100)],
            cpuPercent: 0,
            footprint: .zero,
            footprintDelta: .zero,
            growth: .steady
        )
    }

    // MARK: - Size is never a signal

    /// The load-bearing counterexample. The largest group on the machine, by a wide
    /// margin, held flat - it must be cleared, and cleared with stated reasons.
    func testLargeButStableGroupIsClearedWithStatedReasons() throws {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [
                SuspicionScenario.group("virtual-machine", cpu: 12, footprint: .gigabytes(6.13)),
                SuspicionScenario.group("small", cpu: 1, footprint: .megabytes(40)),
            ]
        )
        let report = scenario.replay().report

        XCTAssertEqual(report.verdict("virtual-machine"), Suspicion.none)

        let cleared = try XCTUnwrap(
            report.cleared.first { $0.groupID == "virtual-machine" },
            "the biggest group on the machine must be visibly considered, not silently ignored"
        )
        XCTAssertEqual(cleared.footprint, .gigabytes(6.13))
        XCTAssertFalse(cleared.misses.isEmpty)
        for miss in cleared.misses {
            XCTAssertFalse(miss.detail.isEmpty, "\(miss.signal.code) must say why it did not fire")
        }
        // Cleared groups lead with the largest, so the counterexample is the prominent one.
        XCTAssertEqual(report.cleared.first?.groupID, "virtual-machine")
    }

    /// Size must not be an input to any signal. Scaling every footprint while holding
    /// behaviour constant must not change a single verdict.
    func testScalingEveryFootprintChangesNoVerdict() {
        func verdicts(scale: Double) -> [String: String] {
            let scenario = SuspicionScenario.steadyWindow(
                groups: [
                    SuspicionScenario.group("big", cpu: 10, footprint: .gigabytes(6 * scale)),
                    SuspicionScenario.group("medium", cpu: 5, footprint: .gigabytes(2 * scale)),
                    SuspicionScenario.group("small", cpu: 1, footprint: .megabytes(50 * scale)),
                ]
            )
            return scenario.replay().report.verdicts.mapValues { $0.label ?? "none" }
        }
        XCTAssertEqual(verdicts(scale: 1), verdicts(scale: 10))
        XCTAssertTrue(
            verdicts(scale: 1_000).isEmpty,
            "no footprint, however large, may earn a label by itself"
        )
    }
}
