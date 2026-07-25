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
    /// makes the tool rate-limit. A newly enabled provider is a different question that the
    /// retained value cannot answer at all, so it is not held behind them - otherwise
    /// enabling a provider in Settings leaves it missing from the window for up to the
    /// background interval. Repeating an identical scope is floored exactly as before.
    private var lastRequestedProviders: [QuotaProvider]?
    /// Non-nil while a refresh is in flight, so concurrent callers join it instead of
    /// spawning another subprocess.
    private var inFlight: Task<Module<QuotaSnapshot>, Never>?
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
    public func manualRefreshAvailability() -> (isAvailable: Bool, secondsRemaining: Int) {
        guard let lastAttemptAt else { return (true, 0) }
        let elapsed = clock.now.timeIntervalSince(lastAttemptAt)
        let remaining = Self.manualFloor - elapsed
        return remaining <= 0 ? (true, 0) : (false, Int(remaining.rounded(.up)))
    }

    /// True when the background cadence, or a backoff, says it is time.
    public func isDueForBackgroundRefresh() -> Bool {
        if let retryNotBefore, clock.now < retryNotBefore { return false }
        guard let lastAttemptAt else { return true }
        return clock.now.timeIntervalSince(lastAttemptAt) >= Self.backgroundInterval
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
        if let inFlight { return await inFlight.value }

        // A changed scope still waits out a rate-limit backoff: asking a different question
        // does not make a rate-limited provider ready to answer.
        let scopeChanged = lastRequestedProviders != providers
        let backoffAllows = retryNotBefore.map { clock.now >= $0 } ?? true
        let dueForScopeChange = scopeChanged && backoffAllows

        switch trigger {
        case .manual:
            guard manualRefreshAvailability().isAvailable || dueForScopeChange else { return module }
        case .background:
            guard isDueForBackgroundRefresh() || dueForScopeChange else { return module }
        }

        // Actor-isolated, so `apply` runs on this actor and the state it touches needs
        // no extra synchronisation. The `await` on the runner releases the actor while
        // the subprocess is out, which is what keeps a slow call from blocking anything.
        let task = Task<Module<QuotaSnapshot>, Never> {
            let outcome = await runner.run(providers: providers)
            return apply(outcome: outcome, providers: providers, parser: parser)
        }
        inFlight = task
        lastAttemptAt = clock.now
        lastRequestedProviders = providers
        let result = await task.value
        inFlight = nil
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
                resetBackoff()
                if snapshot.providers.contains(where: { $0.status == .rateLimited }) {
                    applyBackoff(now: now)
                }
            } catch let error as QuotaParseError {
                switch error {
                case let .unsupportedSchema(observed):
                    module.fail(
                        .stale(.unsupportedSchema(observed: observed)),
                        detail: "The quota tool reports schema version \(observed); this build understands version \(QuotaParser.supportedSchemaVersion)."
                    )
                case let .malformed(description):
                    module.fail(.stale(.malformedOutput), detail: description)
                }
            } catch {
                module.fail(.stale(.malformedOutput), detail: String(describing: error))
            }

        case let .failed(exitCode, stderr, stdout):
            // The tool degrades gracefully itself, so a failure exit can still carry a
            // usable body. Try it before giving up.
            if !stdout.isEmpty, let snapshot = try? parser.parse(stdout, requested: Set(providers)),
               !snapshot.providers.isEmpty {
                module.succeed(snapshot, at: now)
                if snapshot.providers.contains(where: { $0.status == .rateLimited }) {
                    applyBackoff(now: now)
                } else {
                    resetBackoff()
                }
                return module
            }
            let combined = stderr.lowercased()
            if combined.contains("rate limit") {
                applyBackoff(now: now)
                module.fail(.rateLimited(retryAt: retryNotBefore), detail: stderr)
            } else {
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
