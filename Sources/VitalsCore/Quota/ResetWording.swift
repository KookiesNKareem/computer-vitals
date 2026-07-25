import Foundation

/// Human-readable reset timing.
///
/// A percentage without a reset time is not a decision: "33% left" only means
/// something next to "resets in 1d 16h". So reset timing stays on every window even
/// though per-card freshness timestamps were removed - it is quota behaviour, not
/// collection freshness.
///
/// It is always phrased as time remaining rather than a raw timestamp the reader has
/// to subtract from, and a countdown is never negative.
public enum ResetWording {
    /// - Parameter resetsAt: nil for a window that carries no reset time. Returns nil
    ///   so the caller renders the percentage alone rather than inventing a countdown.
    public static func text(resetsAt: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)

        // Already elapsed: the window is resetting and the next poll will pick up the
        // new one. Never a negative countdown.
        if remaining <= 0 { return "resetting now" }

        // A second-by-second countdown would be the only animating element on an
        // otherwise calm surface.
        if remaining < 60 { return "resets in under a minute" }

        let totalMinutes = Int(remaining / 60)
        if totalMinutes < 60 {
            return "resets in \(totalMinutes)m"
        }

        let totalHours = totalMinutes / 60
        if totalHours < 24 {
            // The range where the decision is whether to wait, so minutes still matter.
            let minutes = totalMinutes % 60
            return minutes > 0 ? "resets in \(totalHours)h \(minutes)m" : "resets in \(totalHours)h"
        }

        let days = totalHours / 24
        if days <= 7 {
            // Minutes are noise at this distance.
            let hours = totalHours % 24
            return hours > 0 ? "resets in \(days)d \(hours)h" : "resets in \(days)d"
        }

        // Beyond a week a calendar date is easier to reason about than a countdown.
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return "resets \(formatter.string(from: resetsAt))"
    }

    /// Spoken form, so VoiceOver says "1 day 16 hours" rather than "1d 16h".
    public static func accessibilityText(resetsAt: Date?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        if remaining <= 0 { return "resetting now" }
        if remaining < 60 { return "resets in under a minute" }

        let totalMinutes = Int(remaining / 60)
        if totalMinutes < 60 { return "resets in \(plural(totalMinutes, "minute"))" }

        let totalHours = totalMinutes / 60
        if totalHours < 24 {
            let minutes = totalMinutes % 60
            return minutes > 0
                ? "resets in \(plural(totalHours, "hour")) \(plural(minutes, "minute"))"
                : "resets in \(plural(totalHours, "hour"))"
        }

        let days = totalHours / 24
        if days <= 7 {
            let hours = totalHours % 24
            return hours > 0
                ? "resets in \(plural(days, "day")) \(plural(hours, "hour"))"
                : "resets in \(plural(days, "day"))"
        }

        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return "resets on \(formatter.string(from: resetsAt))"
    }

    private static func plural(_ value: Int, _ unit: String) -> String {
        "\(value) \(unit)\(value == 1 ? "" : "s")"
    }
}
