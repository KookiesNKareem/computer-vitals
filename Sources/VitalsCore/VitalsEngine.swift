import Foundation

/// Sampling cadences.
///
/// Every number here is derived from a measured limit rather than chosen. The system
/// interval is cheap enough to be effectively free; the quota interval exists because
/// the provider rate-limits and aggressive polling destroys the live reading the
/// product exists to show.
public struct SamplingCadence: Sendable {
    /// System metrics. A full native pass costs a few milliseconds, so this is well
    /// under a tenth of a percent duty cycle.
    public var system: TimeInterval
    /// Quota background refresh.
    public var quota: TimeInterval

    public static let standard = SamplingCadence(system: 2, quota: QuotaService.backgroundInterval)

    public init(system: TimeInterval, quota: TimeInterval) {
        self.system = system
        self.quota = quota
    }
}

/// Owns sampling, history, and assessment, and publishes one immutable snapshot.
///
/// The engine is an actor: it holds the mutable history the suspicion model needs and
/// is driven from a timer, so concurrency safety is structural. It never touches the
/// UI - the view model on the main actor asks it for a snapshot. That separation is
/// also what keeps a future menu-bar scene cheap: it would observe the same engine.
public actor VitalsEngine {
    private let systemSampler: SystemSampler
    private let quotaService: QuotaService
    private let evaluator: SuspicionEvaluator
    private let clock: VitalsClock
    private var history: ProcessHistoryStore

    private var vitals = Vitals()
    private var providers: [QuotaProvider]
    /// Whether a pass records group history and evaluates suspicion. See `ProcessAnalysis`.
    private let evaluatesSuspicion: Bool
    /// True while the window is visible. A glance surface nobody is looking at should
    /// cost nothing, so sampling stops when the window is closed, hidden, or occluded.
    private var isObserving = false

    public init(
        systemSampler: SystemSampler? = nil,
        quotaRunner: QuotaRunning = QuotaProcessRunner(),
        providers: [QuotaProvider] = QuotaProvider.v1Providers,
        rollUpHelpers: Bool = true,
        thresholds: SuspicionThresholds = .standard,
        clock: VitalsClock = SystemClock(),
        evaluatesSuspicion: Bool = ProcessAnalysis.participatesInSampling
    ) {
        self.evaluatesSuspicion = evaluatesSuspicion
        self.systemSampler = systemSampler ?? SystemSampler(
            rollUpHelpers: rollUpHelpers,
            samplesProcesses: evaluatesSuspicion
        )
        quotaService = QuotaService(runner: quotaRunner, clock: clock)
        evaluator = SuspicionEvaluator(thresholds: thresholds)
        history = ProcessHistoryStore(thresholds: thresholds)
        self.providers = providers
        self.clock = clock
    }

    public var snapshot: Vitals { vitals }

    public func setProviders(_ providers: [QuotaProvider]) {
        self.providers = providers
    }

    public func setRollUpHelpers(_ enabled: Bool) async {
        await systemSampler.setRollUpHelpers(enabled)
        // Group identity changes with the grouping scheme, so history measured under the
        // old scheme says nothing about the new one.
        history.reset()
        vitals.suspicion = .empty
    }

    /// Called when the window becomes visible or hidden.
    ///
    /// Resuming drops the per-process deltas, because group identity cannot survive a gap,
    /// and the suspicion window stays incomplete until a full one has been rebuilt. The
    /// machine-wide CPU and network baselines are kept: a rate across a gap of *unknown*
    /// length is not a rate, but the gap here is measured, and throwing the baseline away
    /// meant a reader who glanced at the window for less than one cadence interval was
    /// shown "measuring…" indefinitely. See `SystemSampler.spansAMeasurableGap`.
    public func setObserving(_ observing: Bool) async {
        guard observing != isObserving else { return }
        isObserving = observing
        if observing {
            await systemSampler.invalidateProcessDeltas()
        }
    }

    public var observing: Bool { isObserving }

    /// One system sampling pass. Also records history and re-evaluates assessments.
    @discardableResult
    public func sampleSystem() async -> Vitals {
        let now = clock.now
        let tick = await systemSampler.sample(now: now)
        let metrics = tick.metrics

        // With every consumer of groups and verdicts dormant, the sampler returns no
        // processes, so there is nothing to record a history for and nothing to judge.
        // Machine health below is unaffected: it is read natively and independently.
        guard evaluatesSuspicion else {
            vitals.system.succeed(metrics, at: now)
            vitals.suspicion = .empty
            return vitals
        }

        if let memory = metrics.memory {
            history.record(
                groups: metrics.processes.groups,
                machine: MachineConditionSample(
                    // No CPU delta yet means no evidence of business, which is the right
                    // reading for the first tick: the machine cannot be judged degraded on a
                    // sample that does not exist.
                    cpuBusyPercent: metrics.cpu.busyPercent ?? 0,
                    pressure: memory.pressure,
                    swapUsed: memory.swapUsed
                ),
                uptime: tick.uptime
            )
        } else {
            history.recordUnreadableMachine(uptime: tick.uptime)
        }
        let report = evaluator.evaluate(
            groups: metrics.processes.groups, history: history, uptime: tick.uptime
        )

        // Verdicts are attached to the groups so a view never has to join two collections
        // and can never render a label against the wrong row.
        var annotated = metrics
        annotated.processes.groups = metrics.processes.groups.map { group in
            var copy = group
            copy.suspicion = report.verdicts[group.groupID] ?? .none
            return copy
        }

        vitals.system.succeed(annotated, at: now)
        vitals.suspicion = report
        return vitals
    }

    /// One quota refresh, subject to the floor, the cadence, and any backoff.
    @discardableResult
    public func refreshQuota(trigger: QuotaService.Trigger) async -> Vitals {
        vitals.quota = await quotaService.refresh(providers: providers, trigger: trigger)
        return vitals
    }

    public func isQuotaDueForBackgroundRefresh() async -> Bool {
        await quotaService.isDueForBackgroundRefresh(for: providers)
    }

    public func manualRefreshAvailability() async -> (isAvailable: Bool, secondsRemaining: Int) {
        await quotaService.manualRefreshAvailability()
    }

    /// A manual refresh: system readings immediately, quota if the floor allows, and the
    /// slow-moving values re-read rather than served from their cache.
    @discardableResult
    public func refreshAll() async -> Vitals {
        await systemSampler.invalidateSlowValues()
        await sampleSystem()
        return await refreshQuota(trigger: .manual)
    }
}
