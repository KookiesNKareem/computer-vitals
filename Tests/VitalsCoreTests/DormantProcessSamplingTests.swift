import XCTest

@testable import VitalsCore

/// Proof that ordinary sampling no longer pays for the dormant process surfaces.
///
/// Enumerating every process and evaluating S1-S4 is the most expensive thing a pass
/// does, and nothing in the shipped app renders the result: the process panel and the
/// diagnostics window are both dormant. These tests fail if that work is reconnected
/// to the tick without a surface to justify it - and, just as importantly, they fail if
/// the implementation is deleted rather than disconnected, because the enabled case
/// must still produce real groups.
final class DormantProcessSamplingTests: XCTestCase {
    func testProcessAnalysisIsDisconnectedFromSamplingWhileSurfacesAreDormant() {
        XCTAssertFalse(
            ProcessAnalysis.participatesInSampling,
            "No shipped surface reads process groups or suspicion, so the tick must not compute them."
        )
    }

    func testAnOrdinarySampleEnumeratesNoProcesses() async {
        let vitals = await VitalsEngine(quotaRunner: StubQuotaRunner(.notInstalled)).sampleSystem()
        let survey = try? XCTUnwrap(vitals.system.value?.processes)

        // This machine is running this test, so a real enumeration could never be empty.
        // Zero is therefore evidence the enumeration did not run, not evidence of a quiet Mac.
        XCTAssertEqual(survey?.totalProcessCount, 0)
        XCTAssertEqual(survey?.unreadableProcessCount, 0)
        XCTAssertEqual(survey?.groups.isEmpty, true)
    }

    func testAnOrdinarySampleEvaluatesNoSuspicion() async {
        let vitals = await VitalsEngine(quotaRunner: StubQuotaRunner(.notInstalled)).sampleSystem()

        XCTAssertTrue(vitals.suspicion.verdicts.isEmpty)
        XCTAssertEqual(vitals.suspicion.headline(in: []) == nil, true)
    }

    /// Machine health is read natively and independently, so disconnecting the process
    /// work must not cost the readings the dashboard actually shows.
    func testMachineHealthStillSamplesWithProcessAnalysisDisconnected() async {
        let vitals = await VitalsEngine(quotaRunner: StubQuotaRunner(.notInstalled)).sampleSystem()
        let metrics = try? XCTUnwrap(vitals.system.value)

        XCTAssertEqual(vitals.system.status, .fresh)
        XCTAssertGreaterThan(metrics?.topology.logicalCores ?? 0, 0)
        XCTAssertGreaterThan(metrics?.memory?.total.bytes ?? 0, 0)
    }

    /// The dormant implementation is preserved, not deleted: turning the switch back on
    /// must still enumerate and group a real machine.
    func testTheDormantImplementationStillWorksWhenReconnected() async {
        let engine = VitalsEngine(
            quotaRunner: StubQuotaRunner(.notInstalled),
            evaluatesSuspicion: true
        )
        let vitals = await engine.sampleSystem()
        let survey = try? XCTUnwrap(vitals.system.value?.processes)

        XCTAssertGreaterThan(survey?.totalProcessCount ?? 0, 0)
        XCTAssertEqual(survey?.groups.isEmpty, false)
    }

    /// `vitals-probe processes` and `watch` build their sampler with the flag set, because a
    /// diagnostic tool that reports an empty machine measures nothing. This is the contract
    /// those two call sites depend on: an explicit opt-in reads real processes on the same
    /// machine where the shipped default reads none.
    func testExplicitOptInEnumeratesWhereTheShippedDefaultDoesNot() async {
        let reconnected = await SystemSampler(samplesProcesses: true).sample(now: Date())
        let shipped = await SystemSampler().sample(now: Date())

        XCTAssertGreaterThan(reconnected.metrics.processes.totalProcessCount, 0)
        XCTAssertEqual(reconnected.metrics.processes.groups.isEmpty, false)
        XCTAssertEqual(shipped.metrics.processes.totalProcessCount, 0)
        XCTAssertEqual(shipped.metrics.processes.groups.isEmpty, true)
    }

    /// Uptime and network rates were measured against the process reading's clock, so
    /// skipping the enumeration must not take uptime with it.
    func testUptimeSurvivesTheDisconnectedEnumeration() async {
        let sampler = SystemSampler(samplesProcesses: false)
        let tick = await sampler.sample(now: Date())

        XCTAssertGreaterThan(tick.uptime, 0)
    }
}
