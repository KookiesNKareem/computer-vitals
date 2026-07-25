import Foundation

/// A provider Computer Vitals knows how to display.
///
/// Grok and Kimi exist here only so Settings can list them as future choices.
/// They are never included in a query while disabled, so no call is made and no
/// error is generated on their behalf.
public enum QuotaProvider: String, CaseIterable, Sendable, Identifiable {
    case claude
    case codex
    case grok
    case kimi

    public var id: String { rawValue }

    /// Display name used before the tool has told us its own label.
    public var defaultLabel: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .grok: "Grok"
        case .kimi: "Kimi"
        }
    }

    /// v1 ships Claude and Codex. The others are inactive Settings entries only.
    public var isAvailableInV1: Bool {
        switch self {
        case .claude, .codex: true
        case .grok, .kimi: false
        }
    }

    public static var v1Providers: [QuotaProvider] { allCases.filter(\.isAvailableInV1) }

    public static var futureProviders: [QuotaProvider] { allCases.filter { !$0.isAvailableInV1 } }
}

/// What kind of cap a window represents. The tool's window list is treated as an
/// open list, so an unrecognised kind still renders using the tool's own label.
public enum QuotaWindowKind: String, Sendable {
    case session
    case weekly
    case model
    case other

    public init(toolValue: String?) {
        switch toolValue {
        case "session": self = .session
        case "weekly": self = .weekly
        case "model": self = .model
        default: self = .other
        }
    }
}

/// One cap within a provider - a session cap, a weekly cap, and a per-model cap
/// are different resources and get separate rows.
public struct QuotaWindow: Sendable, Identifiable, Equatable {
    public let id: String
    /// The tool's own label, used verbatim so a new window type needs no code change.
    public let label: String
    public let kind: QuotaWindowKind
    /// The display value. 0-100.
    public let percentRemaining: Int
    /// Cross-check only; never the number on screen.
    public let percentUsed: Int?
    /// Absent for windows that carry no reset time. Never invented.
    public let resetsAt: Date?

    public init(
        id: String,
        label: String,
        kind: QuotaWindowKind,
        percentRemaining: Int,
        percentUsed: Int?,
        resetsAt: Date?
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.percentRemaining = percentRemaining
        self.percentUsed = percentUsed
        self.resetsAt = resetsAt
    }

    public static func == (lhs: QuotaWindow, rhs: QuotaWindow) -> Bool {
        lhs.id == rhs.id && lhs.percentRemaining == rhs.percentRemaining && lhs.resetsAt == rhs.resetsAt
    }
}

/// A pay-as-you-go balance. Optional, and only some providers report it.
public struct QuotaCredits: Sendable, Equatable {
    public let remaining: Double
    public let isUnlimited: Bool
    public let unit: String

    public init(remaining: Double, isUnlimited: Bool, unit: String) {
        self.remaining = remaining
        self.isUnlimited = isUnlimited
        self.unit = unit
    }
}

/// What the tool said about its own reading for one provider.
public enum QuotaProviderStatus: Sendable, Equatable {
    case fresh
    case stale
    case rateLimited
    case authRequired
    case failed

    /// The tool's status strings are treated as an open set: anything we do not
    /// recognise is `failed`, which has a designed presentation.
    public init(toolValue: String?, stale: Bool) {
        switch toolValue {
        case "fresh": self = stale ? .stale : .fresh
        case "stale": self = .stale
        case "rate_limited", "rateLimited": self = .rateLimited
        case "auth_required", "authRequired": self = .authRequired
        default: self = .failed
        }
    }
}

/// One provider's complete quota reading.
public struct ProviderQuota: Sendable, Identifiable {
    public let provider: QuotaProvider
    /// The tool's own display label.
    public let label: String
    /// Which local source answered, e.g. "oauth" or "cli-rpc". Diagnostics only.
    public let source: String?
    public let plan: String?
    public let windows: [QuotaWindow]
    public let credits: QuotaCredits?
    public let status: QuotaProviderStatus
    /// When the tool refreshed this provider, as distinct from when we ran it.
    public let refreshedAt: Date?
    /// The tool's own message. Diagnostics only - never the daily window, so raw
    /// credential or tool errors cannot leak into the normal dashboard.
    public let message: String?

    public var id: String { provider.rawValue }

    public init(
        provider: QuotaProvider,
        label: String,
        source: String?,
        plan: String?,
        windows: [QuotaWindow],
        credits: QuotaCredits?,
        status: QuotaProviderStatus,
        refreshedAt: Date?,
        message: String?
    ) {
        self.provider = provider
        self.label = label
        self.source = source
        self.plan = plan
        self.windows = windows
        self.credits = credits
        self.status = status
        self.refreshedAt = refreshedAt
        self.message = message
    }

    /// The window the provider's summary gauge shows: its weekly cap when it has
    /// one, otherwise the scarcest window it reported.
    public var headlineWindow: QuotaWindow? {
        windows.first { $0.kind == .weekly }
            ?? windows.min { $0.percentRemaining < $1.percentRemaining }
    }
}

/// The result of one quota refresh across all enabled providers.
public struct QuotaSnapshot: Sendable {
    public let providers: [ProviderQuota]
    /// The schema version the tool reported, retained so an unsupported version
    /// can be named rather than guessed at.
    public let schemaVersion: Int
    public let generatedAt: Date?

    public init(providers: [ProviderQuota], schemaVersion: Int, generatedAt: Date?) {
        self.providers = providers
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
    }

    public func provider(_ provider: QuotaProvider) -> ProviderQuota? {
        providers.first { $0.provider == provider }
    }
}
