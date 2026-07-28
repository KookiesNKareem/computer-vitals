import Foundation
import XCTest

@testable import VitalsCore

/// A reader who only glances at the window must still get CPU and network rates.
///
/// The window stops sampling while it is occluded, which is deliberate. What was not
/// deliberate is that resuming threw the cross-tick baseline away: the first pass after a
/// resume is immediate and the second is a full cadence interval later, so a look shorter
/// than that interval only ever produced one sample, and one sample carries no rate. A
/// window glanced at in one-second bursts showed "measuring… needs two samples" forever.
final class PausedSamplingRatesTests: XCTestCase {

    // MARK: - The bound itself

    /// The gap is measured, not assumed. Both ends of the rule matter: too close together
    /// and there is nothing to divide, too far apart and the answer stops being about now.
    func testAMeasurableGapIsBoundedAtBothEnds() {
        XCTAssertFalse(
            SystemSampler.spansAMeasurableGap(from: 100, to: 100),
            "two readings from the same instant have nothing between them"
        )
        XCTAssertFalse(
            SystemSampler.spansAMeasurableGap(from: 100, to: 99),
            "time does not run backwards; a negative gap is not a rate"
        )
        XCTAssertTrue(
            SystemSampler.spansAMeasurableGap(from: 100, to: 102),
            "the ordinary two-second cadence"
        )
        XCTAssertTrue(
            SystemSampler.spansAMeasurableGap(from: 100, to: 100 + SystemSampler.maximumCarriedGap),
            "a baseline carried across a short pause is still a baseline"
        )
        XCTAssertFalse(
            SystemSampler.spansAMeasurableGap(from: 100, to: 100 + SystemSampler.maximumCarriedGap + 1),
            "past the bound the reading goes back to being an absence, not a stale claim"
        )
    }

    // MARK: - The end-user behaviour

    /// Repeated one-look bursts, each too short for a second pass, must still end up
    /// showing a rate. Before the fix this stayed absent no matter how many times the
    /// reader looked.
    func testRepeatedShortVisibleBurstsEventuallyProduceCPUAndNetworkRates() async throws {
        let engine = VitalsEngine(
            quotaRunner: StubQuotaRunner(.notInstalled),
            providers: []
        )

        var sawCPURate = false
        var sawNetworkRate = false

        // Each iteration is one glance: the window becomes visible, exactly one pass runs,
        // and it is occluded again before the cadence could deliver a second.
        for _ in 0..<20 where !(sawCPURate && sawNetworkRate) {
            await engine.setObserving(true)
            let vitals = await engine.sampleSystem()
            if vitals.system.value?.cpu.busyPercent != nil { sawCPURate = true }
            if vitals.system.value?.network != nil { sawNetworkRate = true }
            await engine.setObserving(false)
            // The kernel's aggregate tick counters advance coarsely, so the gap between
            // glances is real time rather than an assumption.
            try await Task.sleep(for: .milliseconds(120))
        }

        XCTAssertTrue(sawCPURate, "a reader who keeps glancing must eventually see utilisation")
        XCTAssertTrue(sawNetworkRate, "and throughput")
    }

    /// Absence is not zero, and the fix must not have quietly turned the first pass into a
    /// claim. A machine that has been sampled once has no rate yet, and says so.
    func testTheVeryFirstPassStillHasNoRate() async {
        let engine = VitalsEngine(
            quotaRunner: StubQuotaRunner(.notInstalled),
            providers: []
        )
        await engine.setObserving(true)
        let first = await engine.sampleSystem()

        XCTAssertNil(first.system.value?.cpu.busyPercent, "one sample cannot carry a rate")
        XCTAssertNil(first.system.value?.network, "and neither can it carry a throughput")
        XCTAssertNotNil(
            first.system.value?.cpu.loadAverage,
            "load average is kernel-maintained, so it is available immediately"
        )
    }

    /// The occlusion pause itself is a product decision and must survive the fix: a window
    /// nobody is looking at still does no sampling at all.
    func testTheOcclusionPauseIsPreserved() async {
        let engine = VitalsEngine(
            quotaRunner: StubQuotaRunner(.notInstalled),
            providers: []
        )
        await engine.setObserving(true)
        var observing = await engine.observing
        XCTAssertTrue(observing)

        await engine.setObserving(false)
        observing = await engine.observing
        XCTAssertFalse(observing, "an unobserved window must still stop sampling")
    }
}
