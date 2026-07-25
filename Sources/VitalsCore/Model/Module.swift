import Foundation

/// Why a module is not showing a fresh reading.
///
/// The set is deliberately small and closed: each case has a designed
/// presentation, so there is no "unknown error" path that leaks a raw tool
/// message into the daily window.
public enum ModuleStatus: Equatable, Sendable {
    /// The value was sampled successfully and is current.
    case fresh
    /// A previous value survives, but the most recent attempt failed.
    case stale(StaleReason)
    /// The provider is rate limiting. The last good value is still shown.
    case rateLimited(retryAt: Date?)
    /// A configured provider is signed out. Not an error, and never a zero gauge.
    case signedOut
    /// The reading is not obtainable on this machine or in this build.
    case unavailable(UnavailableReason)
    /// Nothing has been sampled yet.
    case loading

    public enum StaleReason: Equatable, Sendable {
        case timedOut
        case toolFailed
        case malformedOutput
        case unsupportedSchema(observed: Int)
    }

    public enum UnavailableReason: Equatable, Sendable {
        /// The quota tool is not installed.
        case toolMissing
        /// The machine has no such hardware (a desktop has no battery).
        case notPresent
        /// Reading it would need elevation this app refuses to take.
        case needsPrivilege
    }

    public var isFresh: Bool { self == .fresh }

    /// True when a value may be on screen but must not read as current.
    public var mustBeMarkedStale: Bool {
        switch self {
        case .fresh, .loading: false
        case .stale, .rateLimited, .signedOut, .unavailable: true
        }
    }
}

/// A sampled value plus the truth about how much to trust it.
///
/// Failure is part of the value rather than an exception, so there is exactly
/// one rendering path. A failed sampler writes a status here and leaves the last
/// good value in place; it never empties a card and never throws into a view.
public struct Module<Value: Sendable>: Sendable {
    /// Last good value, retained across failures.
    public var value: Value?
    /// When `value` was sampled - not when the last attempt was made.
    public var sampledAt: Date?
    public var status: ModuleStatus
    /// The underlying tool's own words, for diagnostics only. Never the daily window.
    public var detail: String?

    public init(
        value: Value? = nil,
        sampledAt: Date? = nil,
        status: ModuleStatus = .loading,
        detail: String? = nil
    ) {
        self.value = value
        self.sampledAt = sampledAt
        self.status = status
        self.detail = detail
    }

    public static var loading: Module<Value> { Module() }

    public func age(at now: Date) -> TimeInterval? {
        sampledAt.map { now.timeIntervalSince($0) }
    }

    /// A value that is safe to present as live.
    public var freshValue: Value? { status.isFresh ? value : nil }

    /// True when a value is on screen that the app cannot stand behind as current.
    public var isShowingStaleValue: Bool { value != nil && status.mustBeMarkedStale }

    // MARK: Transitions
    //
    // These are the only ways a module changes, which is what makes
    // "never display stale values as fresh" testable rather than aspirational.

    public mutating func succeed(_ newValue: Value, at date: Date, detail: String? = nil) {
        value = newValue
        sampledAt = date
        status = .fresh
        self.detail = detail
    }

    /// Records a failed attempt without touching the last good value or its timestamp.
    public mutating func fail(_ status: ModuleStatus, detail: String? = nil) {
        self.status = status
        self.detail = detail
    }

    public func map<T: Sendable>(_ transform: (Value) -> T) -> Module<T> {
        Module<T>(
            value: value.map(transform),
            sampledAt: sampledAt,
            status: status,
            detail: detail
        )
    }
}
