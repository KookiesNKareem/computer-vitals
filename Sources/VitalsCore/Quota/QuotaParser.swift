import Foundation

/// Timestamp parsing for the quota tool's output.
///
/// Real output carries at least two shapes for the same field:
/// `2026-07-25T02:40:00.475642+00:00` from one provider and
/// `2026-07-31T13:07:03.000Z` from another, with fractional digits that vary in
/// length. Rather than guess, every accepted shape is tried in turn, and a value
/// that matches none is treated as "no reset time" instead of as zero.
public enum QuotaTimestamp {
    /// Built per call rather than shared. `ISO8601DateFormatter` is a reference type
    /// with mutable options, so a shared instance would be mutable state crossing
    /// isolation boundaries. Quota output is parsed once every few minutes, so the
    /// allocation cost is irrelevant next to that guarantee.
    private static func makeFormatters() -> [ISO8601DateFormatter] {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let withoutFraction = ISO8601DateFormatter()
        withoutFraction.formatOptions = [.withInternetDateTime]
        return [withFraction, withoutFraction]
    }

    public static func parse(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatters = makeFormatters()
        for formatter in formatters {
            if let date = formatter.date(from: value) { return date }
        }
        // `ISO8601DateFormatter` rejects more than three fractional digits, which the
        // microsecond form uses. Truncate the fraction and retry rather than lose the
        // timestamp.
        if let truncated = truncateFractionalSeconds(value) {
            for formatter in formatters {
                if let date = formatter.date(from: truncated) { return date }
            }
        }
        return nil
    }

    /// "…:00.475642+00:00" becomes "…:00.475+00:00".
    static func truncateFractionalSeconds(_ value: String) -> String? {
        guard let dotIndex = value.firstIndex(of: ".") else { return nil }
        let afterDot = value.index(after: dotIndex)
        guard let digitsEnd = value[afterDot...].firstIndex(where: { !$0.isNumber }) else { return nil }
        let digits = value[afterDot..<digitsEnd]
        guard digits.count > 3 else { return nil }
        let keptEnd = value.index(afterDot, offsetBy: 3)
        return String(value[..<keptEnd]) + String(value[digitsEnd...])
    }
}

/// Why quota output could not be turned into a snapshot.
public enum QuotaParseError: Error, Equatable {
    /// The output was not JSON, or not the shape we decode.
    case malformed(String)
    /// The tool reports a schema version this build does not understand. The
    /// observed number is carried so it can be named on screen rather than guessed.
    case unsupportedSchema(observed: Int)
}

/// Turns quota tool output into the display model.
public struct QuotaParser: Sendable {
    /// The oldest schema version this build accepts.
    public static let minimumSupportedSchemaVersion = 2
    /// The newest schema version this build deliberately accepts. Versions above this
    /// are rejected as unsupported rather than decoded with unknown semantics.
    public static let maximumSupportedSchemaVersion = 3

    public init() {}

    /// - Parameter requested: the providers that were actually asked for. Anything
    ///   outside this set is dropped, so a tool that ever returned more than it was
    ///   asked for could not put an unrequested provider on screen.
    public func parse(_ data: Data, requested: Set<QuotaProvider>) throws -> QuotaSnapshot {
        let payload: QuotaPayload
        do {
            payload = try JSONDecoder().decode(QuotaPayload.self, from: data)
        } catch {
            throw QuotaParseError.malformed(String(describing: error))
        }

        let supported = Self.minimumSupportedSchemaVersion...Self.maximumSupportedSchemaVersion
        guard supported.contains(payload.schemaVersion) else {
            throw QuotaParseError.unsupportedSchema(observed: payload.schemaVersion)
        }

        let providers = payload.providers.compactMap { entry -> ProviderQuota? in
            // Provider identity comes from the tool's own `provider` field, not from
            // array order, so a reordered or padded response cannot mislabel a card.
            guard let provider = QuotaProvider(rawValue: entry.provider.lowercased()),
                  requested.contains(provider)
            else { return nil }

            let windows = (entry.windows ?? []).compactMap { window -> QuotaWindow? in
                // A window with no usable percentage is not renderable, and inventing
                // one would be worse than omitting the row.
                guard let remaining = window.percentRemaining ?? window.percentUsed.map({ 100 - $0 })
                else { return nil }
                return QuotaWindow(
                    id: window.id,
                    label: window.label ?? window.id,
                    kind: QuotaWindowKind(toolValue: window.kind),
                    percentRemaining: min(100, max(0, remaining)),
                    percentUsed: window.percentUsed,
                    resetsAt: QuotaTimestamp.parse(window.resetsAt)
                )
            }

            var credits: QuotaCredits?
            if let payloadCredits = entry.credits {
                credits = QuotaCredits(
                    remaining: payloadCredits.remaining ?? 0,
                    isUnlimited: payloadCredits.unlimited ?? false,
                    unit: payloadCredits.unit ?? "credits"
                )
            }

            return ProviderQuota(
                provider: provider,
                label: entry.label ?? provider.defaultLabel,
                source: entry.source,
                plan: entry.plan,
                windows: windows,
                credits: credits,
                status: QuotaProviderStatus(
                    toolValue: entry.state?.status,
                    stale: entry.state?.stale ?? false
                ),
                refreshedAt: QuotaTimestamp.parse(entry.state?.refreshedAt),
                message: entry.state?.message ?? entry.message
            )
        }

        return QuotaSnapshot(
            providers: providers,
            schemaVersion: payload.schemaVersion,
            generatedAt: QuotaTimestamp.parse(payload.generatedAt)
        )
    }
}
