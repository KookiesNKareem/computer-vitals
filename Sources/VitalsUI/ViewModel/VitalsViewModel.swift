import Foundation
import Observation
import VitalsCore

/// The view model.
///
/// Main-actor isolated and `@Observable`, so publication to SwiftUI happens on the
/// correct actor by construction. All sampling happens inside `VitalsEngine`, which is
/// an actor of its own; this type only awaits snapshots and holds the presentation
/// state the views bind to.
@MainActor
@Observable
public final class VitalsViewModel {
    private let engine: VitalsEngine
    private let preferenceStore: PreferenceStoring
    private let cadence: SamplingCadence
    private let clock: VitalsClock

    // The three modules are published separately rather than as one `Vitals` value.
    //
    // Observation tracks dependencies per property, so a single combined property meant every
    // system tick invalidated every view - including the quota column, which is the largest and
    // most expensive subtree on screen and changes only once every five minutes. Splitting them
    // is the difference between re-rendering the whole window twice a second and re-rendering
    // the part that actually changed.
    public private(set) var quotaModule: Module<QuotaSnapshot> = .loading
    public private(set) var systemModule: Module<SystemMetrics> = .loading
    public private(set) var suspicionReport = SuspicionReport.empty

    /// The combined snapshot. Convenient for tests and for reasoning about the product as a
    /// whole; deliberately not read from a view body, because doing so would reintroduce the
    /// coupling this split exists to remove.
    public var vitals: Vitals {
        Vitals(quota: quotaModule, system: systemModule, suspicion: suspicionReport)
    }
    /// How old the readings on screen are, as of right now.
    ///
    /// Derived rather than stored. A stored snapshot could only be refreshed by a sampling
    /// pass, and every pass computes it immediately after taking a sample - so the value
    /// left behind when sampling stops always reads "Updated 0s ago", and a dashboard that
    /// has not sampled for half an hour presents itself as current. Deriving it means the
    /// age is whatever the clock says whenever anything asks, including a window that is
    /// drawn again after being occluded.
    ///
    /// Cost is unchanged: this reads the two modules, so Observation re-renders the header
    /// exactly when a sample lands and never merely because time passed. A window nobody
    /// is looking at still does nothing at all.
    public var freshness: Freshness { vitals.freshness(at: clock.now) }
    /// Whether the manual refresh control is enabled, and the countdown when it is not.
    public private(set) var manualRefreshAvailable = true
    public private(set) var manualRefreshCountdown = 0
    public private(set) var isRefreshing = false

    public var preferences: VitalsPreferences {
        didSet {
            guard preferences != oldValue else { return }
            preferenceStore.save(preferences)
            applyPreferenceChange(from: oldValue)
        }
    }

    /// Whether first-run setup is showing.
    public var isShowingSetup: Bool { !preferences.hasCompletedSetup }

    private var samplingTask: Task<Void, Never>?
    /// The work the last preference change started, kept so it can be awaited.
    @ObservationIgnored
    private var preferenceWork: Task<Void, Never>?
    /// Windows currently visible, by identifier.
    ///
    /// Sampling runs while any window is visible. A single flag would mean closing a second
    /// window - the diagnostics window, when it was still shipped - stopped sampling for the
    /// dashboard still open behind it.
    @ObservationIgnored
    private var visibleWindows: Set<String> = []
    /// Bumped on every published sample, so derived caches know when they are stale.
    private var sampleGeneration = 0
    /// Not observed: it is a cache of a derived value, and publishing it would invalidate the
    /// very views it exists to make cheaper.
    @ObservationIgnored
    private var sortedGroupCache: (generation: Int, order: ProcessSortOrder, groups: [ProcessGroup])?

    public init(
        engine: VitalsEngine? = nil,
        preferenceStore: PreferenceStoring = UserDefaultsPreferenceStore(),
        cadence: SamplingCadence = .standard,
        clock: VitalsClock = SystemClock()
    ) {
        let loaded = preferenceStore.load()
        self.preferenceStore = preferenceStore
        self.preferences = loaded
        self.cadence = cadence
        self.clock = clock
        self.engine = engine
            ?? VitalsEngine(
                providers: loaded.providersToQuery,
                rollUpHelpers: loaded.rollUpHelpers
            )
    }

    // MARK: - Lifecycle

    /// Reports whether one window is being looked at.
    ///
    /// "Looked at" covers closed, minimised, fully occluded, and app-hidden - see
    /// `WindowVisibilityReporter`. An unobserved window genuinely costs nothing, which is only
    /// true if occlusion counts, not just closing.
    public func setWindowVisible(_ windowID: String, _ isVisible: Bool) {
        let wasObserving = !visibleWindows.isEmpty
        if isVisible {
            visibleWindows.insert(windowID)
        } else {
            visibleWindows.remove(windowID)
        }
        let shouldObserve = !visibleWindows.isEmpty
        guard shouldObserve != wasObserving else { return }
        if shouldObserve {
            startObserving()
        } else {
            stopObserving()
        }
    }

    /// Starts sampling. Called when a window becomes visible.
    public func startObserving() {
        guard samplingTask == nil else { return }
        Task { await engine.setObserving(true) }
        samplingTask = Task { [weak self] in
            // The first pass happens immediately so the window is useful the moment it
            // opens rather than two seconds later.
            await self?.tick()
            while !Task.isCancelled {
                guard let interval = self?.cadence.system else { return }
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                await self?.tick()
            }
        }
    }

    /// Stops sampling. Called when the window is closed, hidden, or occluded, so an
    /// unobserved window genuinely costs nothing.
    public func stopObserving() {
        samplingTask?.cancel()
        samplingTask = nil
        Task { [engine] in await engine.setObserving(false) }
    }

    public var isObserving: Bool { samplingTask != nil }

    // MARK: - Sampling

    private func tick() async {
        let sampled = await engine.sampleSystem()
        systemModule = sampled.system
        suspicionReport = sampled.suspicion
        sampleGeneration += 1
        if await engine.isQuotaDueForBackgroundRefresh() {
            quotaModule = await engine.refreshQuota(trigger: .background).quota
        }
        await refreshDerivedState()
    }

    /// Manual refresh. Coalesced by the engine, floored on the provider scope being asked
    /// about, and never overlapping.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let refreshed = await engine.refreshAll()
        systemModule = refreshed.system
        suspicionReport = refreshed.suspicion
        quotaModule = refreshed.quota
        sampleGeneration += 1
        await refreshDerivedState()
        isRefreshing = false
    }

    private func refreshDerivedState() async {
        let availability = await engine.manualRefreshAvailability()
        manualRefreshAvailable = availability.isAvailable
        manualRefreshCountdown = availability.secondsRemaining
    }

    /// Applied on first launch after the user picks providers.
    public func completeSetup() {
        preferences.hasCompletedSetup = true
    }

    private func applyPreferenceChange(from previous: VitalsPreferences) {
        let providers = preferences.providersToQuery
        let providersChanged = providers != previous.providersToQuery
        let rollUpHelpers = preferences.rollUpHelpers
        let rollUpChanged = rollUpHelpers != previous.rollUpHelpers
        guard providersChanged || rollUpChanged else { return }

        preferenceWork = Task { [weak self] in
            guard let self else { return }
            if rollUpChanged { await engine.setRollUpHelpers(rollUpHelpers) }
            if providersChanged {
                await engine.setProviders(providers)
                // The result is published, not merely produced. Leaving it inside the engine
                // meant a newly enabled provider was queried, answered, and then not shown
                // until the background cadence came round again.
                quotaModule = await engine.refreshQuota(trigger: .manual).quota
                await refreshDerivedState()
            }
        }
    }

    /// Awaits work started by the last preference change.
    ///
    /// A preference change is applied from a `didSet`, which cannot be awaited by the
    /// caller. This exists so a test can observe the published result rather than race it.
    func settlePendingPreferenceWork() async {
        await preferenceWork?.value
    }

    // MARK: - Derived presentation state

    /// Providers to render, in a stable order. Only enabled providers appear, so a
    /// disabled one is absent from the window as well as from the query.
    public var providerCards: [ProviderQuota] {
        guard let snapshot = quotaModule.value else { return [] }
        return preferences.providersToQuery.compactMap(snapshot.provider)
    }

    /// Whether anything is configured to be watched.
    ///
    /// Deliberately separate from `providerCards.isEmpty`, which is also true while the
    /// first reading is outstanding or has failed - a state that must not be reported to
    /// the user as "you have not enabled anything".
    public var hasEnabledProviders: Bool { !preferences.providersToQuery.isEmpty }

    /// Process groups in the current sort order.
    ///
    /// Cached per sample, because a SwiftUI body can be evaluated several times per frame and
    /// this sorts every group on the machine - several hundred of them. Sorting once per tick
    /// instead of once per layout pass was a measurable share of idle CPU.
    public func processGroups(limit: Int? = nil) -> [ProcessGroup] {
        let sorted = sortedGroups()
        guard let limit else { return sorted }
        return Array(sorted.prefix(limit))
    }

    private func sortedGroups() -> [ProcessGroup] {
        guard let survey = systemModule.value?.processes else { return [] }
        if let cache = sortedGroupCache,
           cache.generation == sampleGeneration,
           cache.order == preferences.processSortOrder {
            return cache.groups
        }
        let sorted = survey.sorted(by: preferences.processSortOrder)
        sortedGroupCache = (sampleGeneration, preferences.processSortOrder, sorted)
        return sorted
    }

    /// The single verdict the daily window shows, resolved to a display name.
    ///
    /// The same ordering the diagnostics list uses, so the banner cannot name one group
    /// while the list leads with another.
    public var headlineSuspicion: (name: String, suspicion: Suspicion)? {
        guard let groups = systemModule.value?.processes.groups,
              let headline = suspicionReport.headline(in: groups)
        else { return nil }
        return (headline.displayName, headline.suspicion)
    }

    /// The disk alert row, which the daily window only earns when free space is genuinely
    /// low.
    public var criticalDisk: DiskCapacity? {
        guard let disk = systemModule.value?.disk, disk.isCritical else { return nil }
        return disk
    }

    public var systemMetrics: SystemMetrics? { systemModule.value }
    public var now: Date { clock.now }
}
