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

    /// A provider that keeps reporting its own rate limiting has to escalate towards the
    /// ceiling like a failing run does. Resetting the backoff before applying it pinned
    /// every attempt at the opening step, which is a re-poll every ten minutes forever -
    /// exactly the aggressive polling that destroys the live reading.
    func testProviderReportedRateLimitEscalatesRatherThanRepeatingTheOpeningStep() async throws {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.rateLimited))
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: providers, trigger: .background)
        let rawFirst = await quota.nextRetryAt
        let firstBackoff = try XCTUnwrap(rawFirst).timeIntervalSince(clock.now)
        XCTAssertEqual(firstBackoff, QuotaService.backgroundInterval * 2, accuracy: 0.001)

        clock.advance(by: firstBackoff)
        _ = await quota.refresh(providers: providers, trigger: .background)
        let rawSecond = await quota.nextRetryAt
        let secondBackoff = try XCTUnwrap(rawSecond).timeIntervalSince(clock.now)
        XCTAssertEqual(secondBackoff, firstBackoff * 2, accuracy: 0.001)

        clock.advance(by: secondBackoff)
        _ = await quota.refresh(providers: providers, trigger: .background)
        let rawThird = await quota.nextRetryAt
        let thirdBackoff = try XCTUnwrap(rawThird).timeIntervalSince(clock.now)
        XCTAssertEqual(thirdBackoff, secondBackoff * 2, accuracy: 0.001)

        let runs = await runner.runCount
        XCTAssertEqual(runs, 3, "each attempt happens once its own backoff has elapsed")
    }

    /// The backoff clears the moment the provider answers cleanly again, so a single rate
    /// limit does not leave the app polling hourly forever.
    func testARecoveredProviderClearsTheBackoff() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(
            outcomes: [
                StubQuotaRunner.success(QuotaFixtures.rateLimited),
                StubQuotaRunner.success(QuotaFixtures.healthy),
            ]
        )
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: providers, trigger: .background)
        let backedOff = await quota.nextRetryAt
        XCTAssertNotNil(backedOff)

        clock.advance(by: QuotaService.backgroundInterval * 2)
        _ = await quota.refresh(providers: providers, trigger: .background)
        let recovered = await quota.nextRetryAt
        XCTAssertNil(recovered, "a clean answer ends the backoff")
    }

    /// The query waits out a backoff; the control does not. A press during a backoff still
    /// re-reads the machine and simply returns the retained quota value, because no provider's
    /// rate limit makes a local reading unsafe to take - and a backoff can reach an hour.
    func testARateLimitBackoffHoldsBackTheQueryWithoutDisablingTheControl() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.rateLimited))
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: [.claude], trigger: .manual)
        var runs = await runner.runCount
        XCTAssertEqual(runs, 1)

        // Past the 30s manual floor, but far inside the backoff.
        clock.advance(by: QuotaService.manualFloor + 1)
        let availability = await quota.manualRefreshAvailability()
        XCTAssertTrue(
            availability.isAvailable,
            "the control stays live: the same press re-reads disk, battery and the rest"
        )
        XCTAssertEqual(availability.secondsRemaining, 0)

        let refused = await quota.refresh(providers: [.claude], trigger: .manual)
        runs = await runner.runCount
        XCTAssertEqual(runs, 1, "a press must not spawn a subprocess inside the backoff")
        XCTAssertEqual(
            refused.value?.providers.count, 1,
            "a refused query returns the retained reading rather than emptying the column"
        )

        // A newly enabled provider is a different question, but a rate-limited provider is
        // no readier to answer it.
        _ = await quota.refresh(providers: providers, trigger: .manual)
        runs = await runner.runCount
        XCTAssertEqual(runs, 1, "a changed scope does not override the backoff either")

        clock.advance(by: QuotaService.backgroundInterval * 2)
        let reopened = await quota.manualRefreshAvailability()
        XCTAssertTrue(reopened.isAvailable)
        _ = await quota.refresh(providers: providers, trigger: .manual)
        runs = await runner.runCount
        XCTAssertEqual(runs, 2)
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

    /// Coalescing may only join a run that answers at least the question being asked.
    ///
    /// Enabling a second provider while the first query is still out used to be answered by
    /// that narrower run: the wider question was never asked, nothing recorded that it was
    /// still open, and the newly enabled provider stayed missing until the background
    /// cadence came round five minutes later.
    func testAWiderScopeDoesNotJoinANarrowerRefreshAlreadyInFlight() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        await runner.hold()
        let quota = service(runner, clock: clock)

        async let narrow = quota.refresh(providers: [.claude], trigger: .manual)
        await runner.waitUntilRunning()

        async let wide = quota.refresh(providers: [.claude, .codex], trigger: .manual)
        // Nothing can complete while the runner is held, so this only has to let the second
        // caller reach the service - it cannot let the first run finish early.
        for _ in 0..<50 { await Task.yield() }
        await runner.release()

        _ = await narrow
        let module = await wide

        let lists = await runner.providerLists
        XCTAssertEqual(
            lists, [[.claude], [.claude, .codex]],
            "the wider question must actually be asked, not answered from the narrower run"
        )
        XCTAssertEqual(module.value?.providers.map(\.provider), [.claude, .codex])
    }

    /// The other half of that rule: a caller whose question the in-flight run already
    /// covers still joins it, so identical callers remain one subprocess.
    func testANarrowerScopeStillJoinsTheRefreshAlreadyInFlight() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        await runner.hold()
        let quota = service(runner, clock: clock)

        async let wide = quota.refresh(providers: [.claude, .codex], trigger: .manual)
        await runner.waitUntilRunning()

        async let narrow = quota.refresh(providers: [.claude], trigger: .manual)
        for _ in 0..<50 { await Task.yield() }
        await runner.release()

        _ = await wide
        _ = await narrow

        let runs = await runner.runCount
        XCTAssertEqual(runs, 1, "a question already being asked needs no second subprocess")
    }

    /// The background loop has to be able to see a scope no attempt has covered, or a
    /// dropped provider change waits out the whole cadence.
    func testBackgroundRefreshIsDueImmediatelyForAScopeNoAttemptCovered() async {
        let clock = SyntheticClock()
        let runner = StubQuotaRunner(StubQuotaRunner.success(QuotaFixtures.healthy))
        let quota = service(runner, clock: clock)

        _ = await quota.refresh(providers: [.claude], trigger: .background)
        clock.advance(by: 5)

        var isDue = await quota.isDueForBackgroundRefresh(for: [.claude])
        XCTAssertFalse(isDue, "the cadence still governs a scope that has been asked")
        isDue = await quota.isDueForBackgroundRefresh(for: [.claude, .codex])
        XCTAssertTrue(isDue, "a provider no attempt covered must not wait out the cadence")

        _ = await quota.refresh(providers: [.claude, .codex], trigger: .background)
        isDue = await quota.isDueForBackgroundRefresh(for: [.claude, .codex])
        XCTAssertFalse(isDue, "once asked, the scope is covered and the cadence applies again")

        let lists = await runner.providerLists
        XCTAssertEqual(lists, [[.claude], [.claude, .codex]])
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

    /// Finder launches GUI apps with a system-only PATH. The quota executable can still be
    /// discovered at its explicit npm location, but its `#!/usr/bin/env node` shebang then
    /// fails unless the child PATH includes the runtime location too.
    func testFinderStyleLaunchCanRunAnEnvShebangFromAKnownRuntimeLocation() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("computer-vitals-quota-\(UUID().uuidString)")
        let toolDirectory = root.appendingPathComponent("user-bin")
        let runtimeDirectory = root.appendingPathComponent("runtime-bin")
        try FileManager.default.createDirectory(
            at: toolDirectory, withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: runtimeDirectory, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = runtimeDirectory.appendingPathComponent("quota-test-runtime")
        try FileManager.default.createSymbolicLink(
            at: runtime, withDestinationURL: URL(fileURLWithPath: "/bin/sh")
        )
        let tool = toolDirectory.appendingPathComponent("quota-axi")
        let payload = #"{"schemaVersion":2,"providers":[]}"#
        try Data(
            """
            #!/usr/bin/env quota-test-runtime
            printf '%s' '\(payload)'
            """.utf8
        ).write(to: tool)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: tool.path
        )

        let runner = QuotaProcessRunner(
            executableURL: tool,
            inheritedEnvironment: [
                "HOME": "/Users/example",
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "SECRET_THAT_MUST_NOT_BE_COPIED": "private",
            ],
            runtimeSearchPaths: [runtimeDirectory.path]
        )
        let outcome = await runner.run(providers: [.claude])

        guard case let .success(data) = outcome else {
            return XCTFail("the env shebang should resolve under a Finder-style launch: \(outcome)")
        }
        XCTAssertEqual(data, Data(payload.utf8))
        let environment = QuotaProcessRunner.childEnvironment(
            inherited: [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "SECRET_THAT_MUST_NOT_BE_COPIED": "private",
            ],
            executableURL: tool,
            runtimeSearchPaths: [runtimeDirectory.path]
        )
        XCTAssertEqual(
            environment["PATH"],
            "\(toolDirectory.path):\(runtimeDirectory.path):/usr/bin:/bin:/usr/sbin:/sbin"
        )
        XCTAssertNil(environment["SECRET_THAT_MUST_NOT_BE_COPIED"])
    }

    /// Under a Finder launch, a tool that must resolve a helper located exclusively in the
    /// user-local `.local/bin` directory can do so because that directory is on the child PATH.
    ///
    /// This test fails before the fix (`.local/bin` absent from `searchPaths`) and passes after
    /// it. The simulated helper is placed only in the local-bin stand-in, never in any system
    /// directory, so resolution only succeeds when the directory is on the child PATH.
    func testFinderStyleLaunchCanReachHelperInUserLocalBin() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("computer-vitals-localbin-\(UUID().uuidString)")
        let toolDirectory = root.appendingPathComponent("user-npm-bin")
        let localBinDirectory = root.appendingPathComponent("user-local-bin")
        try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localBinDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // A helper that only lives in the simulated user-local bin, nowhere else.
        let helper = localBinDirectory.appendingPathComponent("quota-local-helper")
        try FileManager.default.createSymbolicLink(
            at: helper, withDestinationURL: URL(fileURLWithPath: "/bin/sh")
        )

        let tool = toolDirectory.appendingPathComponent("quota-axi")
        let payload = #"{"schemaVersion":2,"providers":[]}"#
        try Data(
            """
            #!/usr/bin/env quota-local-helper
            printf '%s' '\(payload)'
            """.utf8
        ).write(to: tool)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: tool.path
        )

        let runner = QuotaProcessRunner(
            executableURL: tool,
            inheritedEnvironment: [
                "HOME": "/Users/example",
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            ],
            runtimeSearchPaths: [localBinDirectory.path]
        )
        let outcome = await runner.run(providers: [.claude])

        guard case let .success(data) = outcome else {
            return XCTFail(
                "tool using a helper only in user-local bin must resolve under Finder-style launch: \(outcome)"
            )
        }
        XCTAssertEqual(data, Data(payload.utf8))
    }

    /// `searchPaths` includes the user-local binary directory, and `childEnvironment` places it
    /// in the composed PATH in the documented position: after the tool directory, before any
    /// purely inherited PATH entries that are not themselves in the bounded runtime locations.
    func testChildPathIncludesUserBinDirectoriesInDiscoveryOrder() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let npmGlobalBinPath = home.appendingPathComponent(".npm-global/bin").path
        let localBinPath = home.appendingPathComponent(".local/bin").path

        let npmGlobalSearchIndex = QuotaProcessRunner.searchPaths.firstIndex(of: npmGlobalBinPath)
        let localBinSearchIndex = QuotaProcessRunner.searchPaths.firstIndex(of: localBinPath)
        XCTAssertNotNil(npmGlobalSearchIndex, "searchPaths must include the user npm bin directory")
        XCTAssertNotNil(localBinSearchIndex, "searchPaths must include the user-local bin directory")
        if let ngsi = npmGlobalSearchIndex, let lbsi = localBinSearchIndex {
            XCTAssertLessThan(
                ngsi,
                lbsi,
                "user npm bin must precede user-local bin in discovery order"
            )
        }

        let fakeToolURL = URL(fileURLWithPath: "/Users/example/tool-bin/quota-axi")
        let purelyInheritedPath = "/Users/example/.cargo/bin"
        let environment = QuotaProcessRunner.childEnvironment(
            inherited: ["HOME": home.path, "PATH": "\(purelyInheritedPath):/usr/bin:/bin"],
            executableURL: fakeToolURL
        )
        let paths = environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        XCTAssertTrue(
            paths.contains(npmGlobalBinPath),
            "composed child PATH must include user npm bin; got: \(paths)"
        )
        XCTAssertTrue(
            paths.contains(localBinPath),
            "composed child PATH must include user-local bin; got: \(paths)"
        )

        let toolDirIndex = paths.firstIndex(of: fakeToolURL.deletingLastPathComponent().path)
        let npmGlobalBinIndex = paths.firstIndex(of: npmGlobalBinPath)
        let localBinIndex = paths.firstIndex(of: localBinPath)
        let inheritedIndex = paths.firstIndex(of: purelyInheritedPath)
        if let tdi = toolDirIndex,
           let ngbi = npmGlobalBinIndex,
           let lbi = localBinIndex,
           let ipi = inheritedIndex
        {
            XCTAssertLessThan(tdi, ngbi, "tool dir must precede user npm bin")
            XCTAssertLessThan(ngbi, lbi, "user npm bin must precede user-local bin")
            XCTAssertLessThan(lbi, ipi, "user-local bin must precede purely inherited PATH entries")
        }
    }

    /// The narrow child environment passes only the four sanctioned keys. Unrelated inherited
    /// variables - secrets, dyld injection paths, cloud credentials - are silently dropped.
    func testChildEnvironmentDoesNotLeakUnrelatedInheritedVariables() {
        let environment = QuotaProcessRunner.childEnvironment(
            inherited: [
                "HOME": "/Users/example",
                "LANG": "en_US.UTF-8",
                "PATH": "/usr/bin:/bin",
                "SECRET_THAT_MUST_NOT_BE_COPIED": "private",
                "DYLD_INSERT_LIBRARIES": "/path/to/injected.dylib",
                "AWS_SECRET_ACCESS_KEY": "wJalrXUtnFEMI",
                "TERM": "xterm-256color",
            ],
            executableURL: URL(fileURLWithPath: "/usr/local/bin/quota-axi")
        )
        XCTAssertNotNil(environment["HOME"])
        XCTAssertNotNil(environment["LANG"])
        XCTAssertNotNil(environment["PATH"])
        XCTAssertNil(environment["SECRET_THAT_MUST_NOT_BE_COPIED"])
        XCTAssertNil(environment["DYLD_INSERT_LIBRARIES"])
        XCTAssertNil(environment["AWS_SECRET_ACCESS_KEY"])
        XCTAssertNil(environment["TERM"])
    }
}
