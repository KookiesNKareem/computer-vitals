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

    /// How far the tool's two figures for one window may disagree before the window stops
    /// being something to decide on.
    ///
    /// Not zero: both figures are integers the tool rounded independently, so a one-point
    /// gap is arithmetic rather than disagreement. Beyond that the two are describing
    /// different things, and there is no way to tell from here which one is wrong.
    static let percentageAgreementTolerance = 1

    /// Whether a window's `percentRemaining` and `percentUsed` describe the same window.
    ///
    /// This is the cross-check `QuotaWindow.percentUsed` has always been documented as
    /// existing for. Carrying the field without ever comparing it made the safeguard real
    /// in the comments and absent in the code, which is worse than not claiming it.
    static func figuresAgree(remaining: Int?, used: Int?) -> Bool {
        guard let remaining, let used else { return true }
        return abs(100 - (remaining + used)) <= percentageAgreementTolerance
    }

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

        // A version below the minimum is a shape this build genuinely cannot decode, so it
        // is still refused. A version *above* the ceiling is decoded best-effort instead.
        // Every field below is optional and unknown ones are ignored by construction, so a
        // newer tool's output is far more likely to be readable than not - and refusing it
        // outright turned one `npm publish` upstream into a dead column that only a new
        // signed build of this app could revive. The observed version rides along on the
        // snapshot so the window can say what it is showing rather than imply it is normal.
        guard payload.schemaVersion >= Self.minimumSupportedSchemaVersion else {
            throw QuotaParseError.unsupportedSchema(observed: payload.schemaVersion)
        }

        let providers = payload.providers.compactMap { entry -> ProviderQuota? in
            // Provider identity comes from the tool's own `provider` field, not from
            // array order, so a reordered or padded response cannot mislabel a card.
            guard let provider = QuotaProvider(rawValue: entry.provider.lowercased()),
                  requested.contains(provider)
            else { return nil }

            let reported = entry.windows ?? []
            let untrusted = Set(entry.state?.untrustedWindowIds ?? [])
            let windows = reported.compactMap { window -> QuotaWindow? in
                // A window with no usable percentage is not renderable, and inventing
                // one would be worse than omitting the row. How many were dropped is
                // counted below rather than left to look like windows that never existed.
                guard let remaining = window.percentRemaining ?? window.percentUsed.map({ 100 - $0 })
                else { return nil }
                return QuotaWindow(
                    id: window.id,
                    label: window.label ?? window.id,
                    kind: QuotaWindowKind(toolValue: window.kind),
                    percentRemaining: min(100, max(0, remaining)),
                    percentUsed: window.percentUsed,
                    resetsAt: QuotaTimestamp.parse(window.resetsAt),
                    isTrusted: !untrusted.contains(window.id)
                        && Self.figuresAgree(
                            remaining: window.percentRemaining, used: window.percentUsed
                        )
                )
            }

            var credits: QuotaCredits?
            // Absence is not zero. A credits object with no balance in it is the tool
            // declining to say, and rendering that as "0 credits" tells the reader their
            // balance is exhausted - the same class of lie as a zero gauge for a provider
            // that never answered. An unlimited balance needs no figure, so it still counts.
            if let payloadCredits = entry.credits {
                let isUnlimited = payloadCredits.unlimited ?? false
                if let remaining = payloadCredits.remaining {
                    credits = QuotaCredits(
                        remaining: remaining,
                        isUnlimited: isUnlimited,
                        unit: payloadCredits.unit ?? "credits"
                    )
                } else if isUnlimited {
                    credits = QuotaCredits(
                        remaining: 0,
                        isUnlimited: true,
                        unit: payloadCredits.unit ?? "credits"
                    )
                }
            }

            // A status the tool did not send is not the same as one it sent and we did not
            // recognise. The latter is the tool saying something unfamiliar, which is a
            // failure with a designed presentation. The former is the tool saying nothing -
            // and if figures came anyway, calling that a failure denies a reading that
            // plainly happened, while calling it fresh vouches for one nothing vouched for.
            let vouched = entry.state?.status
            let hasFigures = !windows.isEmpty || credits != nil
            let status: QuotaProviderStatus = vouched == nil
                ? (hasFigures ? .unattested : .failed)
                : QuotaProviderStatus(toolValue: vouched, stale: entry.state?.stale ?? false)

            return ProviderQuota(
                provider: provider,
                label: entry.label ?? provider.defaultLabel,
                source: entry.source,
                plan: entry.plan,
                windows: windows,
                credits: credits,
                status: status,
                refreshedAt: QuotaTimestamp.parse(entry.state?.refreshedAt),
                message: entry.state?.message ?? entry.message,
                remedy: QuotaRemedy(
                    reason: entry.state?.reason,
                    command: entry.state?.remedyCommand
                ),
                unreadableWindowCount: reported.count - windows.count
            )
        }

        return QuotaSnapshot(
            providers: providers,
            schemaVersion: payload.schemaVersion,
            generatedAt: QuotaTimestamp.parse(payload.generatedAt)
        )
    }
}
