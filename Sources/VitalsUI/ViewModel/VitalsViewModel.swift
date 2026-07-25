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

    /// The whole product state. Views read only this.
    public private(set) var vitals = Vitals()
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

    /// Starts sampling. Called when the window becomes visible.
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
        vitals = await engine.sampleSystem()
        if await engine.isQuotaDueForBackgroundRefresh() {
            vitals = await engine.refreshQuota(trigger: .background)
        }
        await refreshDerivedState()
    }

    /// Manual refresh. Coalesced by the engine, floored per provider, and never
    /// overlapping.
    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        vitals = await engine.refreshAll()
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
        guard let snapshot = vitals.quota.value else { return [] }
        return preferences.providersToQuery.compactMap(snapshot.provider)
    }

    /// Process groups in the current sort order.
    public func processGroups(limit: Int? = nil) -> [ProcessGroup] {
        guard let survey = vitals.system.value?.processes else { return [] }
        let sorted = survey.sorted(by: preferences.processSortOrder)
        guard let limit else { return sorted }
        return Array(sorted.prefix(limit))
    }

    /// The single verdict the daily window shows, resolved to a display name.
    public var headlineSuspicion: (name: String, suspicion: Suspicion)? {
        guard let headline = vitals.suspicion.headline,
              let group = vitals.system.value?.processes.groups.first(where: { $0.groupID == headline.groupID })
        else { return nil }
        return (group.titleWithCount, headline.suspicion)
    }

    /// The disk alert row, which the daily window only earns when free space is genuinely
    /// low.
    public var criticalDisk: DiskCapacity? {
        guard let disk = vitals.system.value?.disk, disk.isCritical else { return nil }
        return disk
    }

    public var systemMetrics: SystemMetrics? { vitals.system.value }
    public var suspicionReport: SuspicionReport { vitals.suspicion }
    public var now: Date { clock.now }
}
