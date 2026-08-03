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
    /// Cross-check only; never the number on screen. Read by the parser to decide
    /// `isTrusted` - a figure carried and never checked is a safeguard in name only.
    public let percentUsed: Int?
    /// Absent for windows that carry no reset time. Never invented.
    public let resetsAt: Date?
    /// False when the tool named this window as one it does not stand behind, or when its
    /// own two figures contradict each other. The row is still drawn - withholding the only
    /// number the reader has is worse than showing a marked one - but it is not presented
    /// as something to decide on.
    public let isTrusted: Bool

    public init(
        id: String,
        label: String,
        kind: QuotaWindowKind,
        percentRemaining: Int,
        percentUsed: Int?,
        resetsAt: Date?,
        isTrusted: Bool = true
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.percentRemaining = percentRemaining
        self.percentUsed = percentUsed
        self.resetsAt = resetsAt
        self.isTrusted = isTrusted
    }

    public static func == (lhs: QuotaWindow, rhs: QuotaWindow) -> Bool {
        lhs.id == rhs.id && lhs.percentRemaining == rhs.percentRemaining
            && lhs.resetsAt == rhs.resetsAt && lhs.isTrusted == rhs.isTrusted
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
    /// Figures arrived, but the tool said nothing about them.
    ///
    /// Distinct from `failed`, which claims the reading did not happen, and from `fresh`,
    /// which claims it is current. Neither is knowable when the tool omits its status, and
    /// asserting either is the kind of invented certainty this product exists not to have.
    /// The figures are shown and marked; the card says only what is true, which is that
    /// nothing vouched for them.
    case unattested

    /// The tool's status strings are treated as an open set: anything we do not
    /// recognise is `failed`, which has a designed presentation. A status the tool did
    /// not send at all is not an unrecognised status - see `QuotaParser`, which resolves
    /// that against whether any figures came with it.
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

/// Something the reader can actually do about a provider that could not be read.
///
/// A closed set, for the same reason `ModuleStatus` is one: the tool's `reason` vocabulary
/// is open and its `remedyCommand` is a raw string, and neither may reach the daily window
/// unexamined. Only reasons this build has designed a sentence for resolve here; anything
/// else stays `nil` and the card keeps its existing wording.
public enum QuotaRemedy: Equatable, Sendable {
    /// The credential exists but macOS withheld Keychain access, so the tool could not read
    /// it. Distinct from being signed out, and the distinction is the whole point: telling
    /// someone who is signed in to sign in again sends them to fix something that is not
    /// broken. The command is carried rather than hard-coded so it stays the tool's own.
    case keychainAccessRequired(command: String)

    /// - Parameters are the tool's `state.reason` and `state.remedyCommand`. A recognised
    ///   reason with no command resolves to nil: a remedy that cannot be named is not one.
    public init?(reason: String?, command: String?) {
        guard let reason, let command, !command.isEmpty else { return nil }
        switch reason {
        case "keychain_access_required": self = .keychainAccessRequired(command: command)
        default: return nil
        }
    }

    /// The command to run, for the one line that names it.
    public var command: String {
        switch self {
        case let .keychainAccessRequired(command): command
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
    /// What the reader can do about a provider that could not be read, when the tool named
    /// something this build recognises. Unlike `message`, this *is* for the daily window:
    /// it is a resolved case, not the tool's prose.
    public let remedy: QuotaRemedy?
    /// Windows the tool sent that carried no usable percentage, and so are not on screen.
    ///
    /// Carried for the same reason `unreadableProcessCount` is: a row silently missing from
    /// a list reads as a row that does not exist. The count is the honest difference between
    /// what the tool reported and what the card can show.
    public let unreadableWindowCount: Int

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
        message: String?,
        remedy: QuotaRemedy? = nil,
        unreadableWindowCount: Int = 0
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
        self.remedy = remedy
        self.unreadableWindowCount = unreadableWindowCount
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
