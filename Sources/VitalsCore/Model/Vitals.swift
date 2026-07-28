import Foundation

/// The complete state of the product. Every sampler writes into one of these
/// modules; nothing else can reach the views.
public struct Vitals: Sendable {
    public var quota: Module<QuotaSnapshot>
    public var system: Module<SystemMetrics>
    /// Assessments live beside the system reading rather than inside it, because
    /// they are derived from history the system sampler does not hold.
    public var suspicion: SuspicionReport

    public init(
        quota: Module<QuotaSnapshot> = .loading,
        system: Module<SystemMetrics> = .loading,
        suspicion: SuspicionReport = .empty
    ) {
        self.quota = quota
        self.system = system
        self.suspicion = suspicion
    }

    /// The dashboard shows freshness exactly once, at the top, rather than
    /// stamping every card.
    public func freshness(at now: Date) -> Freshness {
        Freshness(
            systemAge: system.age(at: now),
            quotaAge: quota.age(at: now),
            systemStale: system.isShowingStaleValue,
            quotaStale: quota.isShowingStaleValue
        )
    }
}

/// The one dashboard-level freshness readout.
public struct Freshness: Sendable, Equatable {
    public let systemAge: TimeInterval?
    public let quotaAge: TimeInterval?
    public let systemStale: Bool
    public let quotaStale: Bool

    public init(systemAge: TimeInterval?, quotaAge: TimeInterval?, systemStale: Bool, quotaStale: Bool) {
        self.systemAge = systemAge
        self.quotaAge = quotaAge
        self.systemStale = systemStale
        self.quotaStale = quotaStale
    }

    /// How old a system reading may be before it stops being current.
    ///
    /// The system cadence is two seconds, so a reading several cadences old means no pass
    /// is running at all - the window is occluded, hidden, or closed and sampling has
    /// stopped. Five of them is far enough out that an ordinary slow pass never trips it.
    public static let systemNotCurrentAfter: TimeInterval = 10

    /// True when the system reading has aged past the point where a pass should have
    /// replaced it.
    ///
    /// Quota is deliberately excluded. Its cadence is five minutes by design, so its age
    /// says nothing about whether the dashboard is being maintained; a quota reading that
    /// is genuinely not current is already carried by `quotaStale`.
    public var systemNotCurrent: Bool {
        guard let systemAge else { return false }
        return systemAge > Self.systemNotCurrentAfter
    }

    /// True when anything on screen is not current, which turns the readout amber
    /// and makes it name the age.
    ///
    /// Age counts, not just a failed read. A dashboard whose sampling has stopped keeps
    /// showing perfectly good figures that are simply no longer being maintained, and
    /// presenting those as live is the same lie as presenting a retained value as fresh.
    public var isDegraded: Bool { systemStale || quotaStale || systemNotCurrent }

    /// "Updated 2s ago · quota 1m ago"
    public var summary: String {
        var parts: [String] = []
        if let systemAge {
            parts.append("Updated \(Self.relative(systemAge)) ago")
        } else {
            parts.append("Measuring…")
        }
        if let quotaAge {
            parts.append("quota \(Self.relative(quotaAge)) ago")
        }
        return parts.joined(separator: " · ")
    }

    /// Spoken form, because "2s" does not read well aloud.
    public var accessibilitySummary: String {
        var parts: [String] = []
        if let systemAge {
            parts.append("System readings updated \(Self.spoken(systemAge)) ago")
        } else {
            parts.append("System readings still measuring")
        }
        if let quotaAge {
            parts.append("quota updated \(Self.spoken(quotaAge)) ago")
        }
        if isDegraded {
            parts.append("some readings are not current")
        }
        return parts.joined(separator: ", ")
    }

    public static func relative(_ interval: TimeInterval) -> String {
        let seconds = Int(max(0, interval.rounded()))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }

    public static func spoken(_ interval: TimeInterval) -> String {
        let seconds = Int(max(0, interval.rounded()))
        if seconds < 60 { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        if seconds < 3600 {
            let minutes = seconds / 60
            return "\(minutes) minute\(minutes == 1 ? "" : "s")"
        }
        let hours = seconds / 3600
        return "\(hours) hour\(hours == 1 ? "" : "s")"
    }
}
