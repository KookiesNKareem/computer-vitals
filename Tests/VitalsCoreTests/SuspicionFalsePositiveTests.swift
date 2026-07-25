import XCTest

@testable import VitalsCore

/// The false-positive corpus: the feature's real acceptance gate.
///
/// The failure mode of any "what is slowing my Mac" feature is confident nonsense -
/// blaming whatever happens to be biggest, or whatever happens to be busy. Each
/// scenario below is a real, ordinary shape of workload observed on a healthy machine,
/// and every one must produce **no strong label**.
///
/// The shapes are reconstructed from the behaviour of real workloads (a virtual machine
/// holding memory flat, a browser spread across helpers, a compile, an app launch, a
/// sustained render), not captured from any particular machine, so no process data from
/// a real Mac is committed to this repository.
final class SuspicionFalsePositiveTests: XCTestCase {
    private let thresholds = SuspicionThresholds.standard

    /// Asserts a whole scenario is clean: no strong labels anywhere.
    private func assertNoStrongLabel(
        _ scenario: SuspicionScenario,
        _ description: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let report = scenario.replay().report
        let strong = report.strongGroupIDs
        XCTAssertTrue(
            strong.isEmpty,
            "\(description): expected no strong suspicion, got \(strong.sorted()) with reasons "
                + strong.map { "\($0): \(report.verdict($0).reasons.map(\.detail))" }.joined(separator: "; "),
            file: file,
            line: line
        )
    }

    private var sampleCount: Int { thresholds.expectedSampleCount }

    // MARK: - The large-but-stable cases

    /// A virtual machine holding six gigabytes flat. The largest process on the machine
    /// by a wide margin, and doing exactly its job.
    func testFlatSixGigabyteVirtualMachineIsNeverFlagged() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [
                SuspicionScenario.group("virtual-machine", cpu: 12, footprint: .gigabytes(6.13)),
                SuspicionScenario.group("editor", cpu: 8, footprint: .megabytes(520)),
                SuspicionScenario.group("shell", cpu: 1, footprint: .megabytes(30)),
            ]
        )
        assertNoStrongLabel(scenario, "flat 6 GB virtual machine")
        XCTAssertTrue(scenario.replay().report.labelledGroupIDs.isEmpty, "not even a worth-checking label")
    }

    /// The same virtual machine on a machine that *is* degraded, for an unrelated
    /// reason. It was already busy before anything changed, so its onset cannot
    /// correlate and it holds its memory flat.
    func testFlatVirtualMachineIsNotFlaggedEvenWhenTheMachineIsDegraded() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [SuspicionScenario.group("virtual-machine", cpu: 12, footprint: .gigabytes(6.13))],
            machine: SuspicionScenario.machine(cpu: 88, pressure: .warning, swap: .gigabytes(2.5))
        )
        assertNoStrongLabel(scenario, "flat virtual machine on a degraded machine")
    }

    /// A browser's web content spread over twenty helpers: multiple gigabytes in total,
    /// churning a little as tabs render, holding steady overall.
    func testTwentyHelperBrowserGroupIsNeverFlagged() {
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<sampleCount).map { index in
            // Ordinary churn: the total wanders by a few hundred megabytes and the helper
            // count moves as tabs come and go.
            let wobble = sin(Double(index) / 9) * 180
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "browser-helpers",
                        cpu: 20 + wobble / 12,
                        footprint: .megabytes(4_530 + wobble),
                        members: 18 + (index % 5)
                    ),
                    SuspicionScenario.group("browser", cpu: 6, footprint: .megabytes(278)),
                ],
                machine: SuspicionScenario.machine(cpu: 22, swap: .gigabytes(1.7)),
                interval: thresholds.sampleInterval
            )
        }
        assertNoStrongLabel(scenario, "20-helper browser group")
    }

    /// A browser group that grows a lot because the user opened many tabs - on a machine
    /// that has plenty of headroom, so nothing actually got worse.
    func testBrowserGroupGrowingOnAHealthyMachineIsNotFlagged() {
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<sampleCount).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "browser-helpers",
                        cpu: 35,
                        footprint: .megabytes(1_200 + Double(index) * 22),
                        members: 8 + index / 12
                    )
                ],
                machine: SuspicionScenario.machine(cpu: 30, pressure: .nominal, swap: .gigabytes(1.7)),
                interval: thresholds.sampleInterval
            )
        }
        assertNoStrongLabel(scenario, "browser growing with headroom available")
    }

    // MARK: - The transient-load cases

    /// A compile: genuinely heavy, on every core, and then finished.
    func testCompileBurstIsNeverFlagged() {
        var scenario = SuspicionScenario()
        let burstEnd = sampleCount * 45 / 100
        scenario.ticks = (0..<sampleCount).map { index in
            let compiling = index < burstEnd
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "swift-frontend",
                        cpu: compiling ? 780 : 0,
                        footprint: .megabytes(compiling ? 1_400 : 60),
                        members: compiling ? 10 : 0
                    ),
                    SuspicionScenario.group("editor", cpu: 12, footprint: .megabytes(520)),
                ],
                machine: SuspicionScenario.machine(
                    cpu: compiling ? 95 : 14,
                    swap: .gigabytes(1.6)
                ),
                interval: thresholds.sampleInterval
            )
        }
        assertNoStrongLabel(scenario, "compile burst that finishes")
    }

    /// An app launching: a short, sharp spike in CPU and a fast climb to its resting
    /// footprint. The single most common thing that looks like a runaway and is not.
    func testApplicationLaunchSpikeIsNeverFlagged() {
        var scenario = SuspicionScenario()
        let launchEnd = 15  // 30 seconds of launch
        scenario.ticks = (0..<sampleCount).map { index in
            let launching = index < launchEnd
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "big-app",
                        cpu: launching ? 420 : 6,
                        // Climbs to its resting size during launch, then holds.
                        footprint: .megabytes(launching ? 120 + Double(index) * 60 : 1_020)
                    )
                ],
                machine: SuspicionScenario.machine(cpu: launching ? 78 : 16),
                interval: thresholds.sampleInterval
            )
        }
        assertNoStrongLabel(scenario, "app launch spike")
    }

    /// A sustained render or export: one signal, legitimately - it really is using the
    /// CPU for minutes - but it is doing what the user asked and nothing else fires.
    func testSteadyHighCPURenderNeverReachesStrong() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [
                SuspicionScenario.group("renderer", cpu: 690, footprint: .megabytes(880)),
                SuspicionScenario.group("editor", cpu: 10, footprint: .megabytes(520)),
            ],
            machine: SuspicionScenario.machine(cpu: 92, swap: .gigabytes(1.7))
        )
        assertNoStrongLabel(scenario, "steady high-CPU render")

        // It is allowed to be worth checking - that is the level's purpose - but never
        // strong, because sustained CPU alone is one signal.
        let verdict = scenario.replay().report.verdict("renderer")
        if verdict.hasLabel { XCTAssertEqual(verdict.label, "Worth checking") }
    }

    /// A machine that is degraded by something the app cannot even see - system daemons
    /// it has no permission to read. Nothing the app *can* see may be blamed for it.
    func testDegradedMachineWithNoVisibleCauseBlamesNothing() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [
                SuspicionScenario.group("editor", cpu: 14, footprint: .megabytes(520)),
                SuspicionScenario.group("shell", cpu: 2, footprint: .megabytes(30)),
                SuspicionScenario.group("notes", cpu: 1, footprint: .megabytes(180)),
            ],
            machine: SuspicionScenario.machine(cpu: 94, pressure: .warning, swap: .gigabytes(2.6))
        )
        assertNoStrongLabel(scenario, "degraded machine with no visible candidate")
        XCTAssertTrue(
            scenario.replay().report.labelledGroupIDs.isEmpty,
            "a degraded machine is not itself evidence against any particular group"
        )
    }

    /// Memory pressure rising for an unrelated reason while a large group sits flat.
    func testPressureRisingAroundAFlatLargeGroupIsNotAttributedToIt() {
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<sampleCount).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group("virtual-machine", cpu: 11, footprint: .gigabytes(6.13)),
                    SuspicionScenario.group("cache", cpu: 3, footprint: .megabytes(900)),
                ],
                machine: SuspicionScenario.machine(
                    cpu: 30,
                    pressure: index < sampleCount / 2 ? .nominal : .warning,
                    swap: .megabytes(1_600 + Double(index) * 6)
                ),
                interval: thresholds.sampleInterval
            )
        }
        assertNoStrongLabel(scenario, "pressure rising around flat groups")
    }

    /// A whole corpus run, asserting the aggregate the acceptance bar names: zero false
    /// strong labels across every ordinary shape.
    func testEntireCorpusProducesZeroStrongLabels() {
        var strongLabelsAcrossCorpus = 0
        let corpus: [(String, SuspicionScenario)] = [
            ("flat virtual machine", SuspicionScenario.steadyWindow(
                groups: [SuspicionScenario.group("vm", cpu: 12, footprint: .gigabytes(6.13))]
            )),
            ("idle machine", SuspicionScenario.steadyWindow(
                groups: [SuspicionScenario.group("idle", cpu: 0, footprint: .megabytes(40))]
            )),
            ("steady render", SuspicionScenario.steadyWindow(
                groups: [SuspicionScenario.group("renderer", cpu: 690, footprint: .megabytes(880))],
                machine: SuspicionScenario.machine(cpu: 92)
            )),
            ("many quiet groups", SuspicionScenario.steadyWindow(
                groups: (0..<40).map {
                    SuspicionScenario.group("g\($0)", cpu: Double($0) / 8, footprint: .megabytes(Double($0) * 12))
                }
            )),
        ]
        for (name, scenario) in corpus {
            let strong = scenario.replay().report.strongGroupIDs
            strongLabelsAcrossCorpus += strong.count
            XCTAssertTrue(strong.isEmpty, "\(name) produced \(strong.sorted())")
        }
        XCTAssertEqual(strongLabelsAcrossCorpus, 0, "the corpus is the acceptance gate for this feature")
    }

    // MARK: - The model still works

    /// The corpus would be worthless if the model simply never spoke. One genuine
    /// runaway must still be labelled.
    func testTheModelStillLabelsAGenuineRunaway() {
        let onset = sampleCount / 4
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<sampleCount).map { index in
            let active = index >= onset
            return SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "runaway",
                        cpu: active ? 310 : 2,
                        footprint: .megabytes(630 + (active ? Double(index - onset) * 25 : 0)),
                        members: active ? 41 : 6
                    ),
                    // The counterexample sits right beside it and stays cleared.
                    SuspicionScenario.group("virtual-machine", cpu: 12, footprint: .gigabytes(6.13)),
                ],
                machine: SuspicionScenario.machine(
                    cpu: active ? 92 : 12,
                    pressure: active ? .warning : .nominal,
                    swap: .megabytes(1_000 + (active ? Double(index - onset) * 8 : 0))
                ),
                interval: thresholds.sampleInterval
            )
        }
        let report = scenario.replay().report
        XCTAssertEqual(report.strongGroupIDs, ["runaway"])
        XCTAssertFalse(
            report.verdict("virtual-machine").isStrong,
            "the bigger process, right beside the runaway, must still be cleared"
        )
    }
}
