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
    public private(set) var freshness = Freshness(
        systemAge: nil, quotaAge: nil, systemStale: false, quotaStale: false
    )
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
    /// Windows currently visible, by identifier.
    ///
    /// Sampling runs while any window is visible. A single flag would mean closing the
    /// diagnostics window stopped sampling for the dashboard still open behind it.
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

    /// Manual refresh. Coalesced by the engine, floored per provider, and never
    /// overlapping.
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
        freshness = await engine.freshness()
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
        if providers != previous.providersToQuery {
            Task { [engine] in
                await engine.setProviders(providers)
                await engine.refreshQuota(trigger: .manual)
            }
        }
        if preferences.rollUpHelpers != previous.rollUpHelpers {
            let enabled = preferences.rollUpHelpers
            Task { [engine] in await engine.setRollUpHelpers(enabled) }
        }
    }

    // MARK: - Derived presentation state

    /// Providers to render, in a stable order. Only enabled providers appear, so a
    /// disabled one is absent from the window as well as from the query.
    public var providerCards: [ProviderQuota] {
        guard let snapshot = quotaModule.value else { return [] }
        return preferences.providersToQuery.compactMap(snapshot.provider)
    }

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
    public var headlineSuspicion: (name: String, suspicion: Suspicion)? {
        guard let headline = suspicionReport.headline,
              let group = systemModule.value?.processes.groups.first(where: { $0.groupID == headline.groupID })
        else { return nil }
        return (group.titleWithCount, headline.suspicion)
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
