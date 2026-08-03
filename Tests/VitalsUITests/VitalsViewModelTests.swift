import VitalsCore
import XCTest

@testable import VitalsUI

/// View-model behaviour.
///
/// Driven against a stub quota runner and an in-memory preference store, so none of this
/// touches the real user's defaults or spawns a subprocess.
@MainActor
final class VitalsViewModelTests: XCTestCase {

    private func makeModel(
        preferences: VitalsPreferences = VitalsPreferences(),
        quotaOutcome: QuotaRunOutcome = .success(Data(UIFixtures.healthyQuotaJSON.utf8)),
        clock: SyntheticClock = SyntheticClock()
    ) -> (VitalsViewModel, InMemoryPreferenceStore) {
        let store = InMemoryPreferenceStore(preferences)
        let engine = VitalsEngine(
            quotaRunner: FixedQuotaRunner(outcome: quotaOutcome),
            providers: preferences.providersToQuery,
            clock: clock
        )
        return (
            VitalsViewModel(engine: engine, preferenceStore: store, clock: clock),
            store
        )
    }

    // MARK: - First run

    /// First launch must show setup, because the app has not been told which providers to
    /// watch yet.
    func testFirstLaunchShowsSetup() {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: false))
        XCTAssertTrue(model.isShowingSetup)
    }

    /// Merely constructing the model, sampling, or refreshing must not silently mark setup
    /// complete - that would skip the only choice the user is asked to make.
    func testSetupIsNotCompletedAsASideEffect() async {
        let (model, store) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: false))
        await model.refresh()
        XCTAssertTrue(model.isShowingSetup, "refreshing must not complete setup")
        XCTAssertFalse(store.load().hasCompletedSetup, "nothing may write hasCompletedSetup but completeSetup()")
    }

    func testCompletingSetupPersistsAndDismisses() {
        let (model, store) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: false))
        model.completeSetup()
        XCTAssertFalse(model.isShowingSetup)
        XCTAssertTrue(store.load().hasCompletedSetup)
    }

    func testCompletedSetupIsRememberedAcrossLaunches() {
        let store = InMemoryPreferenceStore(VitalsPreferences(hasCompletedSetup: true))
        let model = VitalsViewModel(
            engine: VitalsEngine(quotaRunner: FixedQuotaRunner(outcome: .notInstalled)),
            preferenceStore: store
        )
        XCTAssertFalse(model.isShowingSetup)
    }

    // MARK: - Provider scoping

    /// Only enabled providers may appear as cards, so a disabled provider is absent from
    /// the window as well as from the query.
    func testOnlyEnabledProvidersProduceCards() async {
        let (model, _) = makeModel(
            preferences: VitalsPreferences(enabledProviders: [.claude], hasCompletedSetup: true)
        )
        await model.refresh()
        XCTAssertEqual(model.providerCards.map(\.provider), [.claude])
    }

    func testDisabledFutureProvidersAreNeverQueryable() {
        var preferences = VitalsPreferences(hasCompletedSetup: true)
        // Even a preference file that somehow contained a future provider must not produce
        // a query for it.
        preferences.enabledProviders = [.claude, .codex, .grok, .kimi]
        XCTAssertEqual(preferences.providersToQuery, [.claude, .codex])
    }

    func testProviderCardsFollowTheConfiguredOrderNotTheToolOrder() async {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        await model.refresh()
        XCTAssertEqual(model.providerCards.map(\.provider), [.claude, .codex])
    }

    /// Enabling a provider must show it now, not at the next background cadence. The
    /// refresh it triggers is published rather than left inside the engine, and a changed
    /// provider scope is a different question so the manual floor does not withhold it.
    func testEnablingAProviderPublishesTheNewReadingImmediately() async {
        let (model, _) = makeModel(
            preferences: VitalsPreferences(enabledProviders: [.claude], hasCompletedSetup: true)
        )
        await model.refresh()
        XCTAssertEqual(model.providerCards.map(\.provider), [.claude])

        model.preferences.enabledProviders = [.claude, .codex]
        await model.settlePendingPreferenceWork()

        XCTAssertEqual(
            model.providerCards.map(\.provider), [.claude, .codex],
            "a newly enabled provider must not be missing until the background cadence comes round"
        )
    }

    // MARK: - What the quota column says when it has no cards

    /// The state the user sees after a failed first refresh. Both providers are enabled, so
    /// telling them nothing is enabled is a factually wrong statement about their own
    /// settings - and it hides the wording that describes what actually happened.
    func testFailedFirstQuotaRefreshNamesTheFailureRatherThanTheSettings() async {
        let (model, _) = makeModel(quotaOutcome: .timedOut)
        await model.refresh()

        XCTAssertTrue(model.providerCards.isEmpty)
        XCTAssertTrue(model.hasEnabledProviders)

        let state = QuotaColumnState.resolve(
            module: model.quotaModule,
            providers: model.providerCards,
            hasEnabledProviders: model.hasEnabledProviders
        )
        guard case let .noReadingYet(note) = state else {
            return XCTFail("expected the failure to be named, got \(state)")
        }
        XCTAssertTrue(note.contains("took too long"), note)
        XCTAssertTrue(note.contains("No quota windows have been read yet."), note)
        XCTAssertFalse(note.contains("previous reading"), "there is no previous reading to show")
    }

    /// The settings message belongs to exactly one state: nothing is enabled.
    func testTheSettingsMessageAppearsOnlyWhenNothingIsEnabled() async {
        let (model, _) = makeModel(
            preferences: VitalsPreferences(enabledProviders: [], hasCompletedSetup: true),
            quotaOutcome: .timedOut
        )
        await model.refresh()

        XCTAssertFalse(model.hasEnabledProviders)
        XCTAssertEqual(
            QuotaColumnState.resolve(
                module: model.quotaModule,
                providers: model.providerCards,
                hasEnabledProviders: model.hasEnabledProviders
            ),
            .noProvidersEnabled
        )
    }

    /// A failure *after* a good reading keeps the cards and says the retained value is what
    /// is on screen, which is the opposite closing sentence from the case above.
    func testFailureAfterAGoodReadingKeepsTheCardsAndSaysSo() async {
        let clock = SyntheticClock()
        let store = InMemoryPreferenceStore(VitalsPreferences(hasCompletedSetup: true))
        let runner = SequencedQuotaRunner(
            outcomes: [.success(Data(UIFixtures.healthyQuotaJSON.utf8)), .timedOut]
        )
        let model = VitalsViewModel(
            engine: VitalsEngine(quotaRunner: runner, clock: clock),
            preferenceStore: store,
            clock: clock
        )

        await model.refresh()
        clock.advance(by: 60)
        await model.refresh()

        let state = QuotaColumnState.resolve(
            module: model.quotaModule,
            providers: model.providerCards,
            hasEnabledProviders: model.hasEnabledProviders
        )
        guard case let .cards(note) = state, let note else {
            return XCTFail("expected retained cards with a failure line, got \(state)")
        }
        XCTAssertTrue(note.contains("Showing the previous reading."), note)
    }

    /// Having a retry time to name does not excuse the column from saying what is on screen
    /// behind the line. It is the same closing sentence every other failure carries, and
    /// leaving it off made the one branch that knows the most say the least.
    func testARateLimitWithARetryTimeStillSaysWhatIsOnScreen() async {
        let clock = SyntheticClock()
        let store = InMemoryPreferenceStore(VitalsPreferences(hasCompletedSetup: true))
        let runner = SequencedQuotaRunner(
            outcomes: [.success(Data(UIFixtures.healthyQuotaJSON.utf8))]
        )
        let model = VitalsViewModel(
            engine: VitalsEngine(quotaRunner: runner, clock: clock),
            preferenceStore: store,
            clock: clock
        )
        await model.refresh()

        var module = model.quotaModule
        module.fail(.rateLimited(retryAt: clock.now.addingTimeInterval(300)))

        let state = QuotaColumnState.resolve(
            module: module,
            providers: model.providerCards,
            hasEnabledProviders: model.hasEnabledProviders
        )
        guard case let .cards(note) = state, let note else {
            return XCTFail("expected retained cards with a failure line, got \(state)")
        }
        XCTAssertTrue(note.contains("rate limiting"), note)
        XCTAssertTrue(note.contains("Retrying at"), note)
        XCTAssertTrue(note.contains("Showing the previous reading."), note)
        XCTAssertFalse(note.contains(".Showing"), "the sentences have run together: \(note)")
    }

    /// Before anything has been attempted the column waits, and says so without blaming
    /// anything.
    func testLoadingBeforeTheFirstAttemptSaysItIsReading() {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        XCTAssertEqual(
            QuotaColumnState.resolve(
                module: model.quotaModule,
                providers: model.providerCards,
                hasEnabledProviders: model.hasEnabledProviders
            ),
            .noReadingYet("Reading quota windows…")
        )
    }

    /// A refresh that succeeds and returns nothing for the enabled providers - a renamed or
    /// dropped provider in the tool's output - must not leave the column claiming forever
    /// that it is still reading. The last attempt completed; the sentence has to follow it.
    func testASuccessfulRefreshThatReturnedNothingDoesNotClaimItIsStillReading() async {
        let (model, _) = makeModel(quotaOutcome: .success(Data(UIFixtures.emptyQuotaJSON.utf8)))
        await model.refresh()

        XCTAssertTrue(model.providerCards.isEmpty)
        XCTAssertTrue(model.hasEnabledProviders)
        XCTAssertEqual(model.quotaModule.status, .fresh, "the run itself succeeded")

        let state = QuotaColumnState.resolve(
            module: model.quotaModule,
            providers: model.providerCards,
            hasEnabledProviders: model.hasEnabledProviders
        )
        guard case let .noWindowsReturned(note) = state else {
            return XCTFail("expected the completed-but-empty refresh to be named, got \(state)")
        }
        XCTAssertTrue(note.contains("no quota windows"), note)
        XCTAssertFalse(note.contains("Reading quota windows"), "the attempt is over: \(note)")
        // A tool that omits a provider it could not authenticate looks exactly like a
        // renamed one from here, so the sign-in route is offered as a condition to check
        // rather than asserted as the cause.
        XCTAssertTrue(note.contains("signed in"), note)
        // Nothing may send the reader to a window that carries no quota content.
        XCTAssertFalse(note.contains("Diagnostics"), "there is no quota surface there: \(note)")
    }

    /// A missing tool still collapses the whole column, whatever else is true.
    func testMissingToolOutranksEveryOtherQuotaState() async {
        let (model, _) = makeModel(quotaOutcome: .notInstalled)
        await model.refresh()
        XCTAssertEqual(
            QuotaColumnState.resolve(
                module: model.quotaModule,
                providers: model.providerCards,
                hasEnabledProviders: model.hasEnabledProviders
            ),
            .toolMissing
        )
    }

    // MARK: - Degradation reaches the view model honestly

    func testMissingQuotaToolLeavesSystemReadingsIntact() async {
        let (model, _) = makeModel(quotaOutcome: .notInstalled)
        await model.refresh()

        XCTAssertEqual(model.vitals.quota.status, .unavailable(.toolMissing))
        XCTAssertTrue(model.providerCards.isEmpty)
        // The whole point of the module boundary: one failure does not cascade.
        XCTAssertNotNil(model.systemMetrics, "system readings must survive a missing quota tool")
        XCTAssertEqual(model.vitals.system.status, .fresh)
    }

    func testStaleQuotaIsReportedAsStaleInTheFreshnessReadout() async {
        let clock = SyntheticClock()
        let store = InMemoryPreferenceStore(VitalsPreferences(hasCompletedSetup: true))
        let runner = SequencedQuotaRunner(
            outcomes: [.success(Data(UIFixtures.healthyQuotaJSON.utf8)), .timedOut]
        )
        let model = VitalsViewModel(
            engine: VitalsEngine(quotaRunner: runner, clock: clock),
            preferenceStore: store,
            clock: clock
        )

        await model.refresh()
        XCTAssertFalse(model.freshness.quotaStale)
        XCTAssertFalse(model.freshness.isDegraded)

        clock.advance(by: 60)
        await model.refresh()

        XCTAssertTrue(model.freshness.quotaStale, "a retained value must be marked, not presented as live")
        XCTAssertTrue(model.freshness.isDegraded)
        XCTAssertEqual(model.vitals.quota.value?.providers.count, 2, "the last good value survives")
    }

    func testFreshnessSummaryNamesTheAgeOfEachModule() async {
        let clock = SyntheticClock()
        let (model, _) = makeModel(clock: clock)
        await model.refresh()
        clock.advance(by: 125)

        let freshness = Freshness(systemAge: 125, quotaAge: 125, systemStale: false, quotaStale: false)
        XCTAssertEqual(freshness.summary, "Updated 2m ago · quota 2m ago")
        XCTAssertTrue(freshness.accessibilitySummary.contains("2 minutes"))
        _ = model
    }

    // MARK: - Process presentation

    func testProcessGroupsFollowTheSelectedSortOrder() async {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        await model.refresh()

        model.preferences.processSortOrder = .cpu
        let byCPU = model.processGroups()
        for index in 1..<max(1, byCPU.count) {
            XCTAssertGreaterThanOrEqual(byCPU[index - 1].cpuPercent, byCPU[index].cpuPercent)
        }

        model.preferences.processSortOrder = .memory
        let byMemory = model.processGroups()
        for index in 1..<max(1, byMemory.count) {
            XCTAssertGreaterThanOrEqual(byMemory[index - 1].footprint, byMemory[index].footprint)
        }
    }

    func testProcessGroupLimitIsRespected() async {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        await model.refresh()
        XCTAssertLessThanOrEqual(model.processGroups(limit: 4).count, 4)
    }

    /// A freshly launched app has not observed a full window, so it must offer no verdict.
    func testNoSuspicionHeadlineBeforeAFullWindowHasBeenObserved() async {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        await model.refresh()
        XCTAssertNil(model.headlineSuspicion, "one sample cannot support an assessment")
        XCTAssertFalse(model.suspicionReport.window.isComplete)
    }

    // MARK: - Manual refresh discipline

    func testManualRefreshIsFlooredAndReportsTheCountdown() async throws {
        let clock = SyntheticClock()
        let (model, _) = makeModel(clock: clock)

        await model.refresh()
        let firstSampledAt = try XCTUnwrap(model.vitals.quota.sampledAt)

        // Inside the floor: the control reports the wait rather than silently doing nothing,
        // and the quota timestamp does not move because no refresh happened.
        clock.advance(by: 5)
        await model.refresh()
        XCTAssertFalse(model.manualRefreshAvailable)
        XCTAssertEqual(model.manualRefreshCountdown, Int(QuotaService.manualFloor) - 5)
        XCTAssertEqual(model.vitals.quota.sampledAt, firstSampledAt)

        // Past the floor the control reopens.
        clock.advance(by: QuotaService.manualFloor)
        XCTAssertTrue(model.manualRefreshAvailable == false, "state is stale until the next refresh recomputes it")
        await model.refresh()
        XCTAssertNotEqual(
            model.vitals.quota.sampledAt, firstSampledAt,
            "once the floor has elapsed the refresh must actually happen"
        )
        // Immediately after a successful refresh the floor is in force again, which is the
        // point of it.
        XCTAssertFalse(model.manualRefreshAvailable)
        XCTAssertGreaterThan(model.manualRefreshCountdown, 0)
    }

    func testPreferenceChangesArePersisted() {
        let (model, store) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        model.preferences.rollUpHelpers = false
        XCTAssertFalse(store.load().rollUpHelpers)

        model.preferences.processSortOrder = .memory
        XCTAssertEqual(store.load().processSortOrder, .memory)
    }

    // MARK: - Sampling follows visibility

    /// A glance surface nobody is looking at should cost nothing.
    func testSamplingStopsWhenTheLastWindowBecomesInvisible() {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        XCTAssertFalse(model.isObserving)

        model.setWindowVisible("dashboard", true)
        XCTAssertTrue(model.isObserving)

        model.setWindowVisible("dashboard", false)
        XCTAssertFalse(model.isObserving, "an occluded, minimised, or closed window must stop sampling")
    }

    /// Closing diagnostics must not stop sampling for the dashboard still open behind it, which
    /// is why visibility is reference-counted per window rather than a single flag.
    func testSamplingContinuesWhileAnyWindowRemainsVisible() {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))

        model.setWindowVisible("dashboard", true)
        model.setWindowVisible("diagnostics", true)
        XCTAssertTrue(model.isObserving)

        model.setWindowVisible("diagnostics", false)
        XCTAssertTrue(model.isObserving, "the dashboard is still on screen")

        model.setWindowVisible("dashboard", false)
        XCTAssertFalse(model.isObserving)
    }

    func testRepeatedVisibilityReportsAreIdempotent() {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        model.setWindowVisible("dashboard", true)
        model.setWindowVisible("dashboard", true)
        XCTAssertTrue(model.isObserving)

        model.setWindowVisible("dashboard", false)
        model.setWindowVisible("dashboard", false)
        XCTAssertFalse(model.isObserving)

        // And it can come back.
        model.setWindowVisible("dashboard", true)
        XCTAssertTrue(model.isObserving)
        model.stopObserving()
    }

    // MARK: - Disk

    /// Disk earns a daily row only when it is genuinely urgent.
    func testDiskOnlyReachesTheDailyWindowWhenCritical() async {
        let (model, _) = makeModel(preferences: VitalsPreferences(hasCompletedSetup: true))
        await model.refresh()
        // This machine is not full, so no alert row. If it ever were, the row would appear -
        // that branch is covered by DiskCapacity.isCritical in the core tests.
        if let disk = model.systemMetrics?.disk, !disk.isCritical {
            XCTAssertNil(model.criticalDisk)
        }
    }
}

// MARK: - Test doubles

/// Always returns the same outcome.
private struct FixedQuotaRunner: QuotaRunning {
    let timeout: TimeInterval = 4
    let outcome: QuotaRunOutcome
    func run(providers: [QuotaProvider]) async -> QuotaRunOutcome { outcome }
}

/// Returns each outcome in turn, repeating the last.
private actor SequencedQuotaRunner: QuotaRunning {
    nonisolated let timeout: TimeInterval = 4
    private var outcomes: [QuotaRunOutcome]

    init(outcomes: [QuotaRunOutcome]) {
        self.outcomes = outcomes
    }

    func run(providers: [QuotaProvider]) async -> QuotaRunOutcome {
        outcomes.count > 1 ? outcomes.removeFirst() : (outcomes.first ?? .notInstalled)
    }
}

/// Deterministic quota output for view-level tests. Synthetic values, real schema.
enum UIFixtures {
    static let healthyQuotaJSON = """
        {
          "schemaVersion": 2,
          "providers": [
            {
              "provider": "claude",
              "label": "Claude",
              "plan": "testplan",
              "windows": [
                { "id": "seven_day", "label": "week", "kind": "weekly", "percentRemaining": 30,
                  "resetsAt": "2027-01-17T02:00:00.000000+00:00" }
              ],
              "state": { "status": "fresh", "stale": false }
            },
            {
              "provider": "codex",
              "label": "Codex",
              "plan": "testplan",
              "windows": [
                { "id": "weekly", "label": "week", "kind": "weekly", "percentRemaining": 65,
                  "resetsAt": "2027-01-21T13:00:00.000Z" }
              ],
              "credits": { "remaining": 0, "unlimited": false, "unit": "credits" },
              "state": { "status": "fresh", "stale": false }
            }
          ]
        }
        """

    /// A run that completed and said nothing about the providers being watched, which is
    /// what a renamed or dropped provider in the tool's output looks like.
    static let emptyQuotaJSON = """
        { "schemaVersion": 2, "providers": [] }
        """
}
