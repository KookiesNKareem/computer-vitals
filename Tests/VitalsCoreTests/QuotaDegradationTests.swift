import XCTest

@testable import VitalsCore

/// Every branch of the degradation flow.
///
/// The load-bearing rule under all of it: a failed sampler never empties a card and
/// never presents a retained value as current. A partial dashboard is the product
/// working correctly; a blank one is the product broken.
final class QuotaDegradationTests: XCTestCase {
    private let providers = QuotaProvider.v1Providers

    private func service(_ runner: StubQuotaRunner, clock: SyntheticClock) -> QuotaService {
        QuotaService(runner: runner, clock: clock)
    }

    func testFreshRefreshMarksTheValueFreshAndTimestampsIt() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        let module = await service(runner, clock: clock).refresh(providers: providers, trigger: .manual)

        XCTAssertEqual(module.status, .fresh)
        XCTAssertEqual(module.sampledAt, clock.now)
        XCTAssertEqual(module.value?.providers.count, 2)
        XCTAssertNotNil(module.freshValue)
        XCTAssertFalse(module.isShowingStaleValue)
    }

    /// The core promise: after a failure the previous reading is still on screen, still
    /// carries its original timestamp, and is explicitly not fresh.
    func testLastGoodValueSurvivesEveryFailureAndIsNeverShownAsFresh() async throws {
        let failures: [(String, QuotaRunOutcome, ModuleStatus)] = [
            ("timeout", .timedOut, .stale(.timedOut)),
            ("crash", StubQuotaRunner.crash(), .stale(.toolFailed)),
            ("malformed", StubQuotaRunner.success(QuotaFixtures.malformed), .stale(.malformedOutput)),
            (
                "future schema",
                StubQuotaRunner.success(QuotaFixtures.futureSchema),
                .stale(.unsupportedSchema(observed: 3))
            ),
        ]

        for (label, failure, expectedStatus) in failures {
            let clock = SyntheticClock()
            let runner = StubQuotaRunner(outcomes: [StubQuotaRunner.success(QuotaFixtures.healthy), failure])
            let quota = service(runner, clock: clock)

            let good = await quota.refresh(providers: providers, trigger: .manual)
            let goodTimestamp = try XCTUnwrap(good.sampledAt)
            XCTAssertEqual(good.value?.providers.count, 2, "\(label): setup")

            // Move past the manual floor so the second refresh is actually attempted.
            clock.advance(by: 60)
            let degraded = await quota.refresh(providers: providers, trigger: .manual)

            XCTAssertEqual(degraded.status, expectedStatus, "\(label): status")
            XCTAssertEqual(degraded.value?.providers.count, 2, "\(label): last good value must survive")
            XCTAssertEqual(
                degraded.sampledAt, goodTimestamp,
                "\(label): the timestamp must stay at the last *successful* sample, not the failed attempt"
            )
            XCTAssertNil(degraded.freshValue, "\(label): a retained value must never be offered as fresh")
            XCTAssertTrue(degraded.isShowingStaleValue, "\(label): the view must know to mark it")
        }
    }

    /// A missing tool is not a stale reading, because there is nothing to be stale.
    func testMissingToolIsUnavailableRatherThanStale() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(.notInstalled)
        let module = await service(runner, clock: clock).refresh(providers: providers, trigger: .manual)

        XCTAssertEqual(module.status, .unavailable(.toolMissing))
        XCTAssertNil(module.value)
        XCTAssertNil(module.sampledAt)
    }

    func testUnsupportedSchemaNamesTheObservedVersion() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.futureSchema))
        let module = await service(runner, clock: clock).refresh(providers: providers, trigger: .manual)

        XCTAssertEqual(module.status, .stale(.unsupportedSchema(observed: 3)))
        let detail = try XCTUnwrap(module.detail)
        XCTAssertTrue(detail.contains("3"), "the observed version must be named, not guessed at: \(detail)")
    }

    func testRateLimitedFailureKeepsTheValueAndSchedulesARetry() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(
            outcomes: [StubQuotaRunner.success(QuotaFixtures.healthy), StubQuotaRunner.rateLimitedFailure()]
        )
        let quota = service(runner, clock: clock)
        _ = await quota.refresh(providers: providers, trigger: .manual)
        clock.advance(by: 60)
        let module = await quota.refresh(providers: providers, trigger: .manual)

        guard case let .rateLimited(retryAt) = module.status else {
            return XCTFail("expected a rate-limited status, got \(module.status)")
        }
        let retry = try XCTUnwrap(retryAt, "the card shows when the next attempt happens, so it must be known")
        XCTAssertGreaterThan(retry, clock.now)
        XCTAssertEqual(module.value?.providers.count, 2, "the last good value survives a rate limit")
    }

    /// Back off rather than retry immediately: aggressive polling is what destroys the
    /// live reading in the first place.
    func testRateLimitBacksOffAndDoublesRatherThanRetryingImmediately() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.rateLimitedFailure())
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: providers, trigger: .background)
        let firstRetry = await quota.nextRetryAt
        XCTAssertNotNil(firstRetry)


        // Still inside the backoff: a background refresh must not even attempt.
        clock.advance(by: QuotaService.backgroundInterval)
        var isDue = await quota.isDueForBackgroundRefresh()
        XCTAssertFalse(isDue)
        _ = await quota.refresh(providers: providers, trigger: .background)
        var runs = await runner.runCount
        XCTAssertEqual(runs, 1, "backoff must prevent the attempt entirely")

        // Past it: one more attempt, and the backoff doubles.
        clock.advance(by: QuotaService.backgroundInterval * 2)
        isDue = await quota.isDueForBackgroundRefresh()
        XCTAssertTrue(isDue)
        _ = await quota.refresh(providers: providers, trigger: .background)
        runs = await runner.runCount
        XCTAssertEqual(runs, 2)
        let rawSecondRetry = await quota.nextRetryAt
        let secondRetry = try XCTUnwrap(rawSecondRetry)
        XCTAssertGreaterThan(
            secondRetry.timeIntervalSince(clock.now),
            QuotaService.backgroundInterval * 2
        )
    }

    /// A provider reporting its own rate limiting inside an otherwise successful run
    /// still backs the schedule off, and still keeps both providers rendered.
    func testProviderReportedRateLimitBacksOffWithoutLosingTheReading() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.rateLimited))
        let quota = service(runner, clock: clock)
        let module = await quota.refresh(providers: providers, trigger: .manual)

        XCTAssertEqual(module.status, .fresh, "the run itself succeeded")
        XCTAssertEqual(module.value?.provider(.claude)?.status, .rateLimited)
        let retryAt = await quota.nextRetryAt
        XCTAssertNotNil(retryAt, "the schedule must still back off")
    }

    /// A failing exit code can still carry a usable body, because the tool degrades
    /// gracefully itself. Throwing that away would lose a real reading.
    func testFailureExitWithUsableBodyIsStillUsed() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(
            .failed(exitCode: 1, stderr: "one provider unavailable", stdout: Data(QuotaFixtures.healthy.utf8))
        )
        let module = await service(runner, clock: clock).refresh(providers: providers, trigger: .manual)

        XCTAssertEqual(module.status, .fresh)
        XCTAssertEqual(module.value?.providers.count, 2)
    }

    // MARK: - Scheduling discipline

    func testManualRefreshIsFlooredAndReportsTheWait() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: providers, trigger: .manual)
        var runs = await runner.runCount
        XCTAssertEqual(runs, 1)

        clock.advance(by: 10)
        let availability = await quota.manualRefreshAvailability()
        XCTAssertFalse(availability.isAvailable)
        XCTAssertEqual(availability.secondsRemaining, 20, "the button shows the countdown rather than doing nothing")

        _ = await quota.refresh(providers: providers, trigger: .manual)
        runs = await runner.runCount
        XCTAssertEqual(runs, 1, "the floor must prevent the subprocess, not just the UI")

        clock.advance(by: 21)
        let reopened = await quota.manualRefreshAvailability()
        XCTAssertTrue(reopened.isAvailable)
        _ = await quota.refresh(providers: providers, trigger: .manual)
        runs = await runner.runCount
        XCTAssertEqual(runs, 2)
    }

    func testRefusedRefreshReturnsTheRetainedValueWithItsRealAge() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        let quota = service(runner, clock: clock)
        _ = await quota.refresh(providers: providers, trigger: .manual)
        let sampledAt = clock.now

        clock.advance(by: 12)
        let module = await quota.refresh(providers: providers, trigger: .manual)
        XCTAssertEqual(module.sampledAt, sampledAt)
        XCTAssertEqual(try XCTUnwrap(module.age(at: clock.now)), 12, accuracy: 0.001)
    }

    func testBackgroundRefreshWaitsForItsCadence() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        let quota = service(runner, clock: clock)

        var isDue = await quota.isDueForBackgroundRefresh()
        XCTAssertTrue(isDue, "the first refresh is always due")
        _ = await quota.refresh(providers: providers, trigger: .background)

        clock.advance(by: QuotaService.backgroundInterval - 1)
        isDue = await quota.isDueForBackgroundRefresh()
        XCTAssertFalse(isDue)
        clock.advance(by: 2)
        isDue = await quota.isDueForBackgroundRefresh()
        XCTAssertTrue(isDue)
    }

    /// Overlapping subprocesses are prevented: concurrent callers join the refresh
    /// already in flight instead of spawning a second one.
    func testConcurrentRefreshesAreCoalescedIntoOneSubprocess() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        await runner.setArtificialDelay(.milliseconds(120))
        let quota = service(runner, clock: clock)

        // Captured locally so the child tasks do not reach back into the test case,
        // which is not Sendable.
        let requested = providers
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { _ = await quota.refresh(providers: requested, trigger: .manual) }
            }
        }
        let runs = await runner.runCount
        XCTAssertEqual(runs, 1, "eight callers, one subprocess")
    }

    // MARK: - Scoping

    /// Disabled providers are absent from the query itself, not merely hidden in the
    /// UI, so nothing is ever queried on their behalf.
    func testOnlyEnabledProvidersAreEverQueried() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        _ = await service(runner, clock: clock).refresh(providers: providers, trigger: .manual)

        let lists = await runner.providerLists
        XCTAssertEqual(lists, [[.claude, .codex]])
        for list in lists {
            XCTAssertFalse(list.contains(.grok))
            XCTAssertFalse(list.contains(.kimi))
        }
    }

    /// An empty provider list must never become an unscoped query. Without the guard,
    /// omitting `--provider` would make the tool query every provider it knows.
    func testEmptyProviderListDoesNotBecomeAnUnscopedQuery() async {
        let runner = QuotaProcessRunner(executableURL: URL(fileURLWithPath: "/usr/bin/true"))
        let outcome = await runner.run(providers: [])
        guard case let .success(data) = outcome else {
            return XCTFail("expected a synthesised empty result, got \(outcome)")
        }
        let snapshot = try? QuotaParser().parse(data, requested: [])
        XCTAssertEqual(snapshot?.providers.count, 0)
    }
}
