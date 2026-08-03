import Foundation

/// Owns every quota refresh.
///
/// Aggressive polling actively destroys the data this product exists to show: the
/// tool rate-limits, degrades to a cached value, and the live reading is gone. So
/// this service is deliberately restrictive:
///
/// - refreshes are **coalesced**: a caller arriving while one is in flight waits for
///   that result rather than starting a second subprocess;
/// - a **manual floor** stops the refresh button from being an attack on the
///   provider;
/// - a rate limit **backs off** rather than retrying immediately;
/// - the **last good value is retained** across every failure, with honest
///   freshness, so a partial dashboard is the product working rather than broken.
public actor QuotaService {
    /// Minimum seconds between refreshes triggered by the user.
    public static let manualFloor: TimeInterval = 30
    /// Background cadence, far below the observed rate-limit threshold.
    public static let backgroundInterval: TimeInterval = 300
    /// Ceiling on backoff after repeated rate limiting.
    public static let maximumBackoff: TimeInterval = 3600

    private let runner: QuotaRunning
    private let parser = QuotaParser()
    private let clock: VitalsClock

    private var lastAttemptAt: Date?
    /// The provider scope of the last attempt.
    ///
    /// The floors exist to stop the *same* question being asked repeatedly, which is what
    /// makes the tool rate-limit. A newly enabled provider is a question the last attempt
    /// did not cover, so it is not held behind them - otherwise enabling a provider in
    /// Settings leaves it missing from the window for up to the background interval. A
    /// scope the last attempt already covered is floored exactly as before, so narrowing
    /// the scope spawns nothing: the retained value already answers it.
    private var lastRequestedProviders: [QuotaProvider]?
    /// Non-nil while a refresh is in flight, so concurrent callers join it instead of
    /// spawning another subprocess.
    private var inFlight: Task<Module<QuotaSnapshot>, Never>?
    /// The scope that in-flight refresh is asking about.
    ///
    /// Coalescing is keyed on the question, not merely on timing: joining a run that was
    /// never going to ask about the caller's provider returns an answer to a different
    /// question, and leaves nothing behind to say the caller's question is still open.
    private var inFlightProviders: [QuotaProvider]?
    private var module: Module<QuotaSnapshot> = .loading
    private var currentBackoff: TimeInterval = 0
    private var retryNotBefore: Date?

    public init(runner: QuotaRunning, clock: VitalsClock = SystemClock()) {
        self.runner = runner
        self.clock = clock
    }

    public var current: Module<QuotaSnapshot> { module }

    /// Whether the manual refresh control should be enabled, and the countdown to
    /// show when it should not. The button reports the wait rather than silently
    /// doing nothing.
    ///
    /// Only the manual floor is reported here, and deliberately not the rate-limit backoff.
    /// The same press re-reads the whole machine - disk and battery included - and nothing
    /// about a provider rate limiting makes a local reading unsafe to take. A backoff that
    /// can reach an hour would otherwise leave the app's only manual control dead for an
    /// hour. The quota half of that press waits the backoff out on its own, inside
    /// `refresh(providers:trigger:)`, which returns the retained reading rather than an
    /// error. Only a module-level rate limit names the retry time, because only there is it
    /// the module's own state; a provider reporting its own rate limiting inside a
    /// successful run is named on that provider's card instead.
    public func manualRefreshAvailability() -> (isAvailable: Bool, secondsRemaining: Int) {
        guard let lastAttemptAt else { return (true, 0) }
        let remaining = Self.manualFloor - clock.now.timeIntervalSince(lastAttemptAt)
        return remaining <= 0 ? (true, 0) : (false, Int(remaining.rounded(.up)))
    }

    /// True when the background cadence, or a backoff, says it is time.
    ///
    /// - Parameter providers: the scope the caller is about to ask about, when it knows it.
    ///   A scope no attempt has covered is due immediately: it is the background loop that
    ///   has to notice a newly enabled provider if anything else ever drops one, and a
    ///   cadence that cannot see the question would leave it unasked for five minutes.
    ///   Once asked, the scope is covered and the cadence applies again, so this cannot
    ///   turn into repeated polling.
    public func isDueForBackgroundRefresh(for providers: [QuotaProvider]? = nil) -> Bool {
        if let retryNotBefore, clock.now < retryNotBefore { return false }
        guard let lastAttemptAt else { return true }
        if let providers, !Self.covers(lastRequestedProviders, providers) { return true }
        return clock.now.timeIntervalSince(lastAttemptAt) >= Self.backgroundInterval
    }

    /// Whether a run scoped to `scope` answers a request for `request`.
    private static func covers(_ scope: [QuotaProvider]?, _ request: [QuotaProvider]) -> Bool {
        guard let scope else { return false }
        return Set(request).isSubset(of: Set(scope))
    }

    public enum Trigger: Sendable {
        case background
        case manual
    }

    /// Refreshes if allowed, and returns the module either way.
    ///
    /// A refused refresh is not a failure: it returns the retained value with its real
    /// age, which is exactly what "never display stale values as fresh" requires.
    @discardableResult
    public func refresh(providers: [QuotaProvider], trigger: Trigger) async -> Module<QuotaSnapshot> {
        if let inFlight {
            // Joining is only free when the run already out asks at least this question.
            if Self.covers(inFlightProviders, providers) { return await inFlight.value }
            // It does not, so this caller needs its own run - but not an overlapping one.
            // Waiting for the in-flight run to finish keeps the single-subprocess rule and
            // leaves this request to be decided below against the state it leaves behind.
            _ = await inFlight.value
        }

        // A scope the last attempt did not cover still waits out a rate-limit backoff:
        // asking a different question does not make a rate-limited provider ready to answer.
        let backoffAllows = retryNotBefore.map { clock.now >= $0 } ?? true
        let dueForScopeChange = !Self.covers(lastRequestedProviders, providers) && backoffAllows

        switch trigger {
        case .manual:
            // The press is allowed to reach the machine; only the query is held back.
            guard backoffAllows else { return module }
            guard manualRefreshAvailability().isAvailable || dueForScopeChange else { return module }
        case .background:
            guard isDueForBackgroundRefresh(for: providers) else { return module }
        }

        // Actor-isolated, so `apply` runs on this actor and the state it touches needs
        // no extra synchronisation. The `await` on the runner releases the actor while
        // the subprocess is out, which is what keeps a slow call from blocking anything.
        let task = Task<Module<QuotaSnapshot>, Never> {
            let outcome = await runner.run(providers: providers)
            return apply(outcome: outcome, providers: providers, parser: parser)
        }
        inFlight = task
        inFlightProviders = providers
        lastAttemptAt = clock.now
        lastRequestedProviders = providers
        let result = await task.value
        // Only this run's owner clears the marker. A caller that waited for an earlier run
        // and then started its own must not have its run declared finished by the one it
        // was waiting on.
        if inFlight == task {
            inFlight = nil
            inFlightProviders = nil
        }
        return result
    }

    private func apply(
        outcome: QuotaRunOutcome,
        providers: [QuotaProvider],
        parser: QuotaParser
    ) -> Module<QuotaSnapshot> {
        let now = clock.now
        switch outcome {
        case let .success(data):
            do {
                let snapshot = try parser.parse(data, requested: Set(providers))
                // A provider can report its own trouble inside a successful run. That is
                // per-provider state, not a module failure: the other provider's reading
                // is still live and must stay live.
                module.succeed(snapshot, at: now)
                updateBackoff(for: snapshot, now: now)
            } catch let error as QuotaParseError {
                switch error {
                case let .unsupportedSchema(observed):
                    module.fail(
                        .stale(.unsupportedSchema(observed: observed)),
                        detail: "The quota tool reports schema version \(observed); this build understands versions \(QuotaParser.minimumSupportedSchemaVersion)–\(QuotaParser.maximumSupportedSchemaVersion)."
                    )
                case let .malformed(description):
                    module.fail(.stale(.malformedOutput), detail: description)
                }
            } catch {
                module.fail(.stale(.malformedOutput), detail: String(describing: error))
            }

        case let .failed(exitCode, stderr, stdout):
            // The tool degrades gracefully itself, so a failure exit can still carry a
            // usable body. Take the reading - throwing it away would lose real figures -
            // but do not call it fresh. The run failed, so nothing here establishes that
            // the body is a live answer rather than a cached one the tool fell back to,
            // and "never present a value we cannot vouch for as current" outranks the
            // convenience of an unmarked card. `fail` keeps both the value and its
            // timestamp, so the figures stay on screen with the marking that says so.
            if !stdout.isEmpty, let snapshot = try? parser.parse(stdout, requested: Set(providers)),
               !snapshot.providers.isEmpty {
                module.succeed(snapshot, at: now)
                module.fail(.stale(.toolFailed), detail: "exit \(exitCode): \(stderr)")
                updateBackoff(for: snapshot, now: now)
                return module
            }
            switch QuotaFailureKind(stderr: stderr) {
            case .rateLimited:
                applyBackoff(now: now)
                module.fail(.rateLimited(retryAt: retryNotBefore), detail: stderr)
            case .signedOut:
                // Not a stale reading and not a fault: nothing is being retained, nothing
                // will change until the user signs in, and the only useful thing to show is
                // the line that says so. Left as a plain tool failure this became "the last
                // refresh did not complete", whose real reason lives in `detail` - which the
                // dashboard deliberately never shows.
                module.fail(.signedOut, detail: stderr)
            case .unclassified:
                module.fail(.stale(.toolFailed), detail: "exit \(exitCode): \(stderr)")
            }

        case .timedOut:
            module.fail(
                .stale(.timedOut),
                detail: "The quota tool took longer than \(Int(runner.timeout))s and was stopped."
            )

        case .notInstalled:
            // Not a stale reading: there is nothing to be stale. The whole column shows a
            // one-line hint and system health keeps working untouched.
            module = Module(value: nil, sampledAt: nil, status: .unavailable(.toolMissing), detail: nil)
        }
        return module
    }

    /// The one place a usable reading decides the schedule, so both routes to one - a
    /// clean run and a failing exit that still carried a body - escalate and clear the
    /// backoff identically. Resetting first and then applying would pin every escalation
    /// at the opening step, which is a re-poll every ten minutes forever.
    private func updateBackoff(for snapshot: QuotaSnapshot, now: Date) {
        if snapshot.providers.contains(where: { $0.status == .rateLimited }) {
            applyBackoff(now: now)
        } else {
            resetBackoff()
        }
    }

    private func applyBackoff(now: Date) {
        currentBackoff = currentBackoff == 0
            ? Self.backgroundInterval * 2
            : min(currentBackoff * 2, Self.maximumBackoff)
        retryNotBefore = now.addingTimeInterval(currentBackoff)
    }

    private func resetBackoff() {
        currentBackoff = 0
        retryNotBefore = nil
    }

    /// When the next attempt will be made, for the one line the rate-limited card shows.
    public var nextRetryAt: Date? { retryNotBefore }
}
