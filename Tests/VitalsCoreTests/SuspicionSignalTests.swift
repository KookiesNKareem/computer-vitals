import XCTest

@testable import VitalsCore

/// Signal thresholds, one at a time.
///
/// Each signal is asserted to fire exactly at its bound and not one sample below it,
/// because a threshold that is approximately right is a threshold that produces
/// confident wrong verdicts.
final class SuspicionSignalTests: XCTestCase {
    private let thresholds = SuspicionThresholds.standard

    // MARK: - S1 sustained CPU

    func testSustainedCPUFiresAtExactlyEightyPercentCoverageAndNotBelow() {
        let total = thresholds.expectedSampleCount

        for (busySamples, shouldFire) in [(total * 80 / 100, true), (total * 79 / 100, false)] {
            var scenario = SuspicionScenario()
            scenario.ticks = (0..<total).map { index in
                SuspicionScenario.Tick(
                    groups: [SuspicionScenario.group("worker", cpu: index < busySamples ? 95 : 5)],
                    machine: SuspicionScenario.machine(),
                    interval: thresholds.sampleInterval
                )
            }
            let fired = scenario.replay().report.signals("worker").contains(.sustainedCPU)
            XCTAssertEqual(
                fired, shouldFire,
                "\(busySamples) of \(total) samples busy: expected S1 fired == \(shouldFire)"
            )
        }
    }

    func testSustainedCPUFiresAtExactlyTheCPUBarAndNotBelow() {
        for (cpu, shouldFire) in [(80.0, true), (79.9, false)] {
            let scenario = SuspicionScenario.steadyWindow(groups: [SuspicionScenario.group("worker", cpu: cpu)])
            XCTAssertEqual(
                scenario.replay().report.signals("worker").contains(.sustainedCPU), shouldFire,
                "group CPU \(cpu)% of one core: expected S1 fired == \(shouldFire)"
            )
        }
    }

    /// A one-tick spike must never be treated as sustained load.
    func testSingleSpikeDoesNotFireSustainedCPU() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("worker", cpu: index == total / 2 ? 800 : 2)],
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        let report = scenario.replay().report
        XCTAssertFalse(report.signals("worker").contains(.sustainedCPU))
        XCTAssertFalse(report.verdict("worker").hasLabel, "a single spike must earn no label at all")
    }

    /// A compile that finishes: heavy for a while, then done. Real, common, and not a
    /// runaway.
    func testCompileBurstThatFinishesDoesNotFireSustainedCPU() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        // Busy for the first 40% of the window, idle after.
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("swift-frontend", cpu: index < total * 40 / 100 ? 400 : 0)],
                machine: SuspicionScenario.machine(cpu: index < total * 40 / 100 ? 85 : 10),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(scenario.replay().report.signals("swift-frontend").contains(.sustainedCPU))
    }

    // MARK: - S2 growth under pressure

    /// Growth alone is not a symptom. A cache filling up on a machine with headroom is
    /// normal behaviour.
    func testGrowthWithoutTheMachineWorseningDoesNotFire() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            let grown = ByteCount.megabytes(1_000 + Double(index) * 20)
            return SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("cache", footprint: grown)],
                // Pressure nominal throughout, swap flat: nothing got worse.
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(scenario.replay().report.signals("cache").contains(.growthUnderPressure))
    }

    func testGrowthFiresOnlyWhenPressureWorsensInTheSameWindow() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            // 1 GB to 4 GB: well past both the 25% and 500 MB bars.
            let grown = ByteCount.megabytes(1_000 + Double(index) * 20)
            return SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("leaker", footprint: grown)],
                machine: SuspicionScenario.machine(
                    pressure: index < total / 2 ? .nominal : .warning
                ),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertTrue(scenario.replay().report.signals("leaker").contains(.growthUnderPressure))
    }

    func testGrowthFiresWhenSwapGrowsEvenWithPressureNominal() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            let grown = ByteCount.megabytes(1_000 + Double(index) * 20)
            let swap = ByteCount.megabytes(500 + Double(index) * 4)  // ~600 MB of growth
            return SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("leaker", footprint: grown)],
                machine: SuspicionScenario.machine(swap: swap),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertTrue(scenario.replay().report.signals("leaker").contains(.growthUnderPressure))
    }

    /// Both growth bars must be cleared: a large process growing 400 MB has moved less
    /// than a small one doubling, and neither alone is enough.
    func testGrowthNeedsBothTheFractionAndTheAbsoluteBar() {
        let total = thresholds.expectedSampleCount

        // Clears 25% but only 400 MB in absolute terms.
        var smallButProportional = SuspicionScenario()
        smallButProportional.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "small", footprint: .megabytes(1_000 + Double(index) * 400 / Double(total))
                    )
                ],
                machine: SuspicionScenario.machine(pressure: index < total / 2 ? .nominal : .warning),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(
            smallButProportional.replay().report.signals("small").contains(.growthUnderPressure),
            "400 MB of growth is below the absolute bar however large the percentage"
        )

        // Clears 500 MB but is only a 10% move on a very large group.
        var largeButFlatProportionally = SuspicionScenario()
        largeButFlatProportionally.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "large", footprint: .megabytes(10_000 + Double(index) * 1_000 / Double(total))
                    )
                ],
                machine: SuspicionScenario.machine(pressure: index < total / 2 ? .nominal : .warning),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(
            largeButFlatProportionally.replay().report.signals("large").contains(.growthUnderPressure),
            "a 10% move is below the fraction bar however many megabytes it is"
        )
    }

    // MARK: - S3 onset correlation

    func testOnsetFiresAtSixtySecondsSeparationAndNotAtSixtyOne() {
        for (separation, shouldFire) in [(60.0, true), (62.0, false)] {
            let total = thresholds.expectedSampleCount
            // The machine degrades a quarter of the way in; the group becomes active
            // `separation` seconds later.
            let machineOnsetIndex = total / 4
            let groupOnsetIndex = machineOnsetIndex + Int(separation / thresholds.sampleInterval)

            var scenario = SuspicionScenario()
            scenario.ticks = (0..<total).map { index in
                SuspicionScenario.Tick(
                    groups: [SuspicionScenario.group("worker", cpu: index >= groupOnsetIndex ? 150 : 1)],
                    machine: SuspicionScenario.machine(cpu: index >= machineOnsetIndex ? 85 : 10),
                    interval: thresholds.sampleInterval
                )
            }
            XCTAssertEqual(
                scenario.replay().report.signals("worker").contains(.onsetCorrelation), shouldFire,
                "\(separation)s of separation: expected S3 fired == \(shouldFire)"
            )
        }
    }

    /// The rule that protects a long-running virtual machine: something already busy
    /// before the machine degraded has no onset to correlate.
    func testAlreadyBusyBeforeTheWindowDoesNotFireOnset() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                // Busy from the very first sample - no transition inside the window.
                groups: [SuspicionScenario.group("vm", cpu: 200)],
                machine: SuspicionScenario.machine(cpu: index >= total / 2 ? 90 : 10),
                interval: thresholds.sampleInterval
            )
        }
        let report = scenario.replay().report
        XCTAssertFalse(
            report.signals("vm").contains(.onsetCorrelation),
            "a group busy before the machine degraded must not be blamed for the later slowdown"
        )
    }

    func testOnsetDoesNotFireWhenMachineHealthNeverDegrades() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [SuspicionScenario.group("worker", cpu: index >= total / 3 ? 150 : 1)],
                machine: SuspicionScenario.machine(cpu: 12),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(scenario.replay().report.signals("worker").contains(.onsetCorrelation))
    }

    // MARK: - S4 multiple symptoms

    /// Being top of one list is ordinary; two independent lists agreeing is the signal.
    func testTopOfOneListAloneDoesNotFireMultipleSymptoms() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    // Top by CPU, but completely flat in memory.
                    SuspicionScenario.group("cpu-only", cpu: 300, footprint: .megabytes(200)),
                    // Top by growth, but no CPU at all.
                    SuspicionScenario.group(
                        "growth-only", cpu: 0, footprint: .megabytes(500 + Double(index) * 30)
                    ),
                    SuspicionScenario.group("idle", cpu: 0, footprint: .megabytes(50)),
                ],
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        let report = scenario.replay().report
        XCTAssertFalse(report.signals("cpu-only").contains(.multipleSymptoms))
        XCTAssertFalse(report.signals("growth-only").contains(.multipleSymptoms))
    }

    func testTopOfBothListsFiresMultipleSymptoms() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "both", cpu: 300, footprint: .megabytes(500 + Double(index) * 30)
                    ),
                    SuspicionScenario.group("idle", cpu: 0, footprint: .megabytes(50)),
                ],
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertTrue(scenario.replay().report.signals("both").contains(.multipleSymptoms))
    }

    /// A completely idle machine must not have its three least-idle groups satisfy half
    /// of S4 just by being at the top of a ranking of nothing.
    func testRankingOfAnIdleMachineFiresNothing() {
        let scenario = SuspicionScenario.steadyWindow(
            groups: [
                SuspicionScenario.group("a", cpu: 0, footprint: .megabytes(300)),
                SuspicionScenario.group("b", cpu: 0, footprint: .megabytes(200)),
                SuspicionScenario.group("c", cpu: 0, footprint: .megabytes(100)),
            ]
        )
        let report = scenario.replay().report
        XCTAssertTrue(report.labelledGroupIDs.isEmpty, "an idle machine must produce no labels")
    }

    /// The magnitude floors. Both rankings must be rankings of *symptoms*: without these,
    /// ordinary browsing on a healthy machine produced a label every few seconds, which
    /// is exactly the noise that teaches a user to ignore the surface.
    func testRankingsRequireMaterialActivityNotJustAPosition() {
        let total = thresholds.expectedSampleCount

        // Mild activity on both axes: top of both lists, but below both floors.
        var mild = SuspicionScenario()
        mild.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "browser",
                        cpu: thresholds.rankingCPUFloor - 20,
                        footprint: .megabytes(4_500 + Double(index) * 0.4)  // ~60 MB of drift
                    ),
                    SuspicionScenario.group("quiet", cpu: 1, footprint: .megabytes(80)),
                ],
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertFalse(
            mild.replay().report.signals("browser").contains(.multipleSymptoms),
            "being top of both lists must not fire while both movements are immaterial"
        )

        // The same shape, but both movements now material.
        var material = SuspicionScenario()
        material.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group(
                        "browser",
                        cpu: thresholds.rankingCPUFloor + 20,
                        footprint: .megabytes(4_500 + Double(index) * 4)  // ~600 MB of growth
                    ),
                    SuspicionScenario.group("quiet", cpu: 1, footprint: .megabytes(80)),
                ],
                machine: SuspicionScenario.machine(),
                interval: thresholds.sampleInterval
            )
        }
        XCTAssertTrue(
            material.replay().report.signals("browser").contains(.multipleSymptoms),
            "two material symptoms agreeing is exactly what S4 is for"
        )
    }

    /// The swap-attribution path needs the same magnitude floors as the two rankings beside
    /// it. A machine that swapped four megabytes has a denominator any wandering group
    /// clears, which fired S4 for every group at once and rendered evidence reading
    /// "accounts for 1250% of the 4 MB of swap growth in this window".
    func testSwapAttributionIgnoresImmaterialSwapMovement() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    // ~50 MB of ordinary drift on a large browser group: nowhere near any bar.
                    SuspicionScenario.group(
                        "browser", cpu: 4, footprint: .megabytes(4_500 + Double(index) * 0.34)
                    ),
                    SuspicionScenario.group("quiet", cpu: 1, footprint: .megabytes(80)),
                ],
                // 4 MB of swap movement across the whole window.
                machine: SuspicionScenario.machine(
                    swap: .megabytes(1_000 + Double(index) * 0.027)
                ),
                interval: thresholds.sampleInterval
            )
        }
        let report = scenario.replay().report
        XCTAssertFalse(
            report.signals("browser").contains(.multipleSymptoms),
            "swap noise must not become a denominator that manufactures attribution"
        )
        XCTAssertTrue(report.labelledGroupIDs.isEmpty, "an ordinary browsing window must stay silent")
    }

    /// The other half of that floor: material swap growth still attributes, and states the
    /// two measured numbers rather than a percentage above one hundred.
    func testSwapAttributionStillFiresOnMaterialSwapGrowth() throws {
        let total = thresholds.expectedSampleCount

        func scenario(groupGrowthPerTick: Double) -> SuspicionScenario {
            var scenario = SuspicionScenario()
            scenario.ticks = (0..<total).map { index in
                SuspicionScenario.Tick(
                    groups: [
                        // No CPU at all, so the two-ranking path cannot fire and only
                        // attribution can produce the hit.
                        SuspicionScenario.group(
                            "leaker",
                            cpu: 0,
                            footprint: .megabytes(1_000 + Double(index) * groupGrowthPerTick)
                        )
                    ],
                    machine: SuspicionScenario.machine(
                        swap: .megabytes(1_000 + Double(index) * 5.4)  // ~800 MB of growth
                    ),
                    interval: thresholds.sampleInterval
                )
            }
            return scenario
        }

        // Growth below the swap growth: a genuine percentage.
        let partial = scenario(groupGrowthPerTick: 3.4).replay().report  // ~500 MB
        let partialHit = try XCTUnwrap(
            partial.verdict("leaker").reasons.first { $0.signal == .multipleSymptoms }
        )
        XCTAssertTrue(partialHit.detail.contains("accounts for"), partialHit.detail)
        XCTAssertTrue(partialHit.detail.contains("6"), "expected a share in the sixties: \(partialHit.detail)")

        // Growth beyond the swap growth: stated as the comparison it is, never as "312%".
        let dominant = scenario(groupGrowthPerTick: 20).replay().report  // ~3 GB
        let dominantHit = try XCTUnwrap(
            dominant.verdict("leaker").reasons.first { $0.signal == .multipleSymptoms }
        )
        XCTAssertTrue(dominantHit.detail.contains("exceeds"), dominantHit.detail)
        XCTAssertFalse(dominantHit.detail.contains("%"), "a share above 100% is not a percentage of anything")
    }

    // MARK: - Signal metadata

    /// Every label must carry its firing signals with measured values, so no label can
    /// ever appear without its evidence.
    func testEveryFiringSignalCarriesAMeasuredDetail() {
        let total = thresholds.expectedSampleCount
        var scenario = SuspicionScenario()
        scenario.ticks = (0..<total).map { index in
            SuspicionScenario.Tick(
                groups: [
                    SuspicionScenario.group("runaway", cpu: 300, footprint: .megabytes(600 + Double(index) * 20))
                ],
                machine: SuspicionScenario.machine(
                    cpu: 90, pressure: index < total / 2 ? .nominal : .warning
                ),
                interval: thresholds.sampleInterval
            )
        }
        let verdict = scenario.replay().report.verdict("runaway")
        XCTAssertTrue(verdict.hasLabel)
        XCTAssertFalse(verdict.reasons.isEmpty)
        for reason in verdict.reasons {
            XCTAssertFalse(reason.detail.isEmpty, "\(reason.signal.code) must state what it measured")
            XCTAssertTrue(
                reason.detail.contains(where: \.isNumber),
                "\(reason.signal.code) detail must carry a measured value, got: \(reason.detail)"
            )
        }
        XCTAssertNotNil(verdict.window, "a label without its observation window is not allowed")
    }

    /// The product says suspicion, never cause.
    func testLabelWordingNeverClaimsCausality() {
        for label in [Suspicion.strong(reasons: [], window: .init(duration: 300, sampleCount: 150, expectedSampleCount: 150, isComplete: true)), .worthChecking(reasons: [], window: .init(duration: 300, sampleCount: 150, expectedSampleCount: 150, isComplete: true))] {
            let text = (label.label ?? "").lowercased()
            for forbidden in ["cause", "responsible", "culprit", "blame", "fault"] {
                XCTAssertFalse(text.contains(forbidden), "\(text) must not claim causality")
            }
        }
        XCTAssertEqual(
            Suspicion.strong(
                reasons: [],
                window: .init(duration: 300, sampleCount: 150, expectedSampleCount: 150, isComplete: true)
            ).label,
            "Strong suspicion"
        )
    }
}
