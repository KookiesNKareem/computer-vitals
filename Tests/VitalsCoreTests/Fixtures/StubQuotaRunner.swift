import Foundation

@testable import VitalsCore

/// A quota runner that returns a scripted outcome on demand, so every degraded path -
/// signed out, stale, rate limited, timeout, missing binary, malformed output,
/// unsupported schema - is reproducible without a real subprocess.
///
/// An actor rather than a locked class: `run` is async, and a plain lock cannot be held
/// across a suspension point.
actor StubQuotaRunner: QuotaRunning {
    nonisolated let timeout: TimeInterval = 4

    private var scripted: [QuotaRunOutcome]
    /// Every provider list this runner was asked for, so a test can prove a disabled
    /// provider was never even queried.
    private(set) var providerLists: [[QuotaProvider]] = []
    /// Makes a run take measurable time, so coalescing can be observed.
    private var artificialDelay: Duration?
    /// Holds every run open until `release()`, so a test can decide what a second caller
    /// does *while* a refresh is genuinely in flight rather than racing a sleep.
    private var isHeld = false
    private var heldRuns: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    init(outcomes: [QuotaRunOutcome]) {
        scripted = outcomes
    }

    init(_ outcome: QuotaRunOutcome) {
        scripted = [outcome]
    }

    var runCount: Int { providerLists.count }

    func setArtificialDelay(_ delay: Duration?) {
        artificialDelay = delay
    }

    func hold() {
        isHeld = true
    }

    func release() {
        isHeld = false
        for run in heldRuns { run.resume() }
        heldRuns.removeAll()
    }

    /// Returns once at least `count` runs have started.
    func waitUntilRunning(count: Int = 1) async {
        guard providerLists.count < count else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func run(providers: [QuotaProvider]) async -> QuotaRunOutcome {
        providerLists.append(providers)
        for waiter in startWaiters { waiter.resume() }
        startWaiters.removeAll()
        // The last scripted outcome repeats, so a test only scripts the transitions it
        // cares about.
        let outcome = scripted.count > 1 ? scripted.removeFirst() : (scripted.first ?? .notInstalled)
        if isHeld { await withCheckedContinuation { heldRuns.append($0) } }
        if let artificialDelay { try? await Task.sleep(for: artificialDelay) }
        return outcome
    }

    // MARK: Convenience outcomes

    static func success(_ json: String) -> QuotaRunOutcome { .success(Data(json.utf8)) }

    static func rateLimitedFailure() -> QuotaRunOutcome {
        .failed(exitCode: 1, stderr: "claude: quota endpoint rate limited", stdout: Data())
    }

    static func crash() -> QuotaRunOutcome {
        .failed(exitCode: 9, stderr: "segmentation fault", stdout: Data())
    }
}
