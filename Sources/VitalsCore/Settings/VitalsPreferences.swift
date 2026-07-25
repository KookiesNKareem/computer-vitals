import Foundation

/// User preferences.
///
/// Stored in `UserDefaults`, which holds no secrets and is inspectable with
/// `defaults read`. Nothing about processes, quota readings, or machine health is
/// persisted anywhere - see `docs/PRIVACY.md`.
public struct VitalsPreferences: Sendable, Equatable {
    /// Which providers are queried. Only providers in this set appear in the argument
    /// list, so a disabled provider is never contacted.
    public var enabledProviders: Set<QuotaProvider>
    /// Whether helper processes roll up under one name.
    public var rollUpHelpers: Bool
    public var processSortOrder: ProcessSortOrder
    /// Whether first-run setup has been completed.
    public var hasCompletedSetup: Bool

    public init(
        enabledProviders: Set<QuotaProvider> = Set(QuotaProvider.v1Providers),
        rollUpHelpers: Bool = true,
        processSortOrder: ProcessSortOrder = .cpu,
        hasCompletedSetup: Bool = false
    ) {
        self.enabledProviders = enabledProviders
        self.rollUpHelpers = rollUpHelpers
        self.processSortOrder = processSortOrder
        self.hasCompletedSetup = hasCompletedSetup
    }

    /// The providers to query, in a stable order, filtered to those v1 actually ships.
    ///
    /// The filter is the enforcement point for "Grok and Kimi are never queried while
    /// disabled": even if a stored preference somehow contained one, it could not reach
    /// the argument list.
    public var providersToQuery: [QuotaProvider] {
        QuotaProvider.v1Providers.filter(enabledProviders.contains)
    }
}

/// Reads and writes preferences.
///
/// A protocol so view-model tests run against an in-memory store rather than the real
/// user's defaults.
public protocol PreferenceStoring: Sendable {
    func load() -> VitalsPreferences
    func save(_ preferences: VitalsPreferences)
}

public struct UserDefaultsPreferenceStore: PreferenceStoring {
    /// `UserDefaults` is documented as thread-safe but is not annotated `Sendable`, so the
    /// guarantee is asserted here rather than worked around with a lock that would add
    /// nothing.
    private nonisolated(unsafe) let defaults: UserDefaults

    private enum Key {
        static let enabledProviders = "enabledProviders"
        static let rollUpHelpers = "rollUpHelpers"
        static let processSortOrder = "processSortOrder"
        static let hasCompletedSetup = "hasCompletedSetup"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> VitalsPreferences {
        var preferences = VitalsPreferences()
        if let stored = defaults.array(forKey: Key.enabledProviders) as? [String] {
            preferences.enabledProviders = Set(stored.compactMap(QuotaProvider.init(rawValue:)))
        }
        if defaults.object(forKey: Key.rollUpHelpers) != nil {
            preferences.rollUpHelpers = defaults.bool(forKey: Key.rollUpHelpers)
        }
        if let order = defaults.string(forKey: Key.processSortOrder),
           let parsed = ProcessSortOrder(rawValue: order) {
            preferences.processSortOrder = parsed
        }
        preferences.hasCompletedSetup = defaults.bool(forKey: Key.hasCompletedSetup)
        return preferences
    }

    public func save(_ preferences: VitalsPreferences) {
        defaults.set(preferences.enabledProviders.map(\.rawValue).sorted(), forKey: Key.enabledProviders)
        defaults.set(preferences.rollUpHelpers, forKey: Key.rollUpHelpers)
        defaults.set(preferences.processSortOrder.rawValue, forKey: Key.processSortOrder)
        defaults.set(preferences.hasCompletedSetup, forKey: Key.hasCompletedSetup)
    }
}

/// In-memory store for tests and previews.
public final class InMemoryPreferenceStore: PreferenceStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var preferences: VitalsPreferences

    public init(_ preferences: VitalsPreferences = VitalsPreferences()) {
        self.preferences = preferences
    }

    public func load() -> VitalsPreferences {
        lock.lock()
        defer { lock.unlock() }
        return preferences
    }

    public func save(_ preferences: VitalsPreferences) {
        lock.lock()
        defer { lock.unlock() }
        self.preferences = preferences
    }
}
