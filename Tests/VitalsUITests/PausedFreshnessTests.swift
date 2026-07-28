import VitalsCore
import XCTest

@testable import VitalsUI

/// A dashboard that has stopped sampling must say so.
///
/// Sampling stops while the window is occluded, which is deliberate. What was not
/// deliberate is that the header went on claiming the reading was current: freshness used
/// to be a stored snapshot refreshed only by a sampling pass, and every pass computed it
/// immediately after taking a sample - so the value left behind always read
/// "Updated 0s ago", in the calm style, however long ago sampling had stopped.
@MainActor
final class PausedFreshnessTests: XCTestCase {

    private struct StubRunner: QuotaRunning {
        let timeout: TimeInterval = 4
        let outcome: QuotaRunOutcome
        func run(providers: [QuotaProvider]) async -> QuotaRunOutcome { outcome }
    }

    private func makeModel(clock: SyntheticClock) -> VitalsViewModel {
        let preferences = VitalsPreferences(hasCompletedSetup: true)
        let engine = VitalsEngine(
            quotaRunner: StubRunner(outcome: .success(Data(UIFixtures.healthyQuotaJSON.utf8))),
            providers: preferences.providersToQuery,
            clock: clock
        )
        return VitalsViewModel(
            engine: engine,
            preferenceStore: InMemoryPreferenceStore(preferences),
            clock: clock
        )
    }

    /// The end-user case, and the one the captain reported: the window is put behind
    /// something, half an hour passes, and the figures on screen are half an hour old.
    func testAPausedDashboardNamesItsRealAgeAndIsMarkedNotCurrent() async {
        let clock = SyntheticClock()
        let model = makeModel(clock: clock)

        await model.refresh()
        XCTAssertEqual(model.freshness.systemAge, 0)
        XCTAssertFalse(model.freshness.isDegraded, "a reading just taken is current")
        XCTAssertEqual(Severity.freshness(model.freshness), .calm)

        model.setWindowVisible("dashboard", true)
        model.setWindowVisible("dashboard", false)
        XCTAssertFalse(model.isObserving, "the occlusion pause is preserved")

        clock.advance(by: 1800)

        XCTAssertEqual(
            model.freshness.systemAge, 1800,
            "the age is what the clock says, not what the last pass recorded"
        )
        XCTAssertEqual(model.freshness.summary, "Updated 30m ago · quota 30m ago")
        XCTAssertTrue(model.freshness.systemNotCurrent)
        XCTAssertTrue(model.freshness.isDegraded)
        XCTAssertEqual(
            Severity.freshness(model.freshness), .warning,
            "and it reaches the reader through the existing not-current treatment"
        )
        XCTAssertTrue(
            model.freshness.accessibilitySummary.contains("some readings are not current"),
            "spoken as well as shown"
        )
    }

    /// Coming back must clear the marking, so the treatment means something.
    func testReturningToTheWindowMakesTheReadingCurrentAgain() async {
        let clock = SyntheticClock()
        let model = makeModel(clock: clock)

        await model.refresh()
        clock.advance(by: 1800)
        XCTAssertTrue(model.freshness.isDegraded)

        await model.refresh()
        XCTAssertFalse(model.freshness.isDegraded, "a fresh pass is current again")
        XCTAssertEqual(Severity.freshness(model.freshness), .calm)
    }

    /// The ordinary two-second cadence must never trip the marking, or the header would
    /// cry wolf on a perfectly healthy dashboard.
    func testTheOrdinaryCadenceIsNeverMarkedNotCurrent() async {
        let clock = SyntheticClock()
        let model = makeModel(clock: clock)
        await model.refresh()

        clock.advance(by: SamplingCadence.standard.system)
        XCTAssertFalse(model.freshness.systemNotCurrent)
        XCTAssertFalse(model.freshness.isDegraded)
        XCTAssertEqual(Severity.freshness(model.freshness), .calm)
    }

    /// Quota is on a five-minute cadence by design, so its age is not evidence that
    /// anything has stopped. Only a genuinely stale quota reading marks the header.
    func testQuotaAgeAloneDoesNotMarkTheHeader() {
        let onlyQuotaIsOld = Freshness(
            systemAge: 1, quotaAge: 290, systemStale: false, quotaStale: false
        )
        XCTAssertFalse(onlyQuotaIsOld.systemNotCurrent)
        XCTAssertFalse(onlyQuotaIsOld.isDegraded)
        XCTAssertEqual(Severity.freshness(onlyQuotaIsOld), .calm)
    }

    /// A window that comes back must sample again. The app is paused, never wedged.
    func testSamplingResumesWhenTheWindowBecomesVisibleAgain() {
        let model = makeModel(clock: SyntheticClock())

        model.setWindowVisible("dashboard", true)
        XCTAssertTrue(model.isObserving)
        model.setWindowVisible("dashboard", false)
        XCTAssertFalse(model.isObserving)
        model.setWindowVisible("dashboard", true)
        XCTAssertTrue(model.isObserving, "a returning window must sample again")
        model.stopObserving()
    }
}
