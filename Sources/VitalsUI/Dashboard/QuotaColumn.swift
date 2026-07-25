import SwiftUI
import VitalsCore

/// What the quota column has to say, resolved before any view is built.
///
/// Separate from the view because the branches are the product: "nothing is configured"
/// and "everything is configured but the first refresh failed" are different sentences,
/// and getting them the wrong way round tells the user a fact about their own settings
/// that is not true. A pure value is something a test can pin; a view body is not.
enum QuotaColumnState: Equatable {
    /// The whole column collapses to an install hint. System health is untouched.
    case toolMissing
    /// Nothing is being watched, which is a settings state rather than a failure.
    case noProvidersEnabled
    /// Providers are configured but no reading has arrived, with the reason when the
    /// last attempt failed and the waiting line when it simply has not landed yet.
    case noReadingYet(String)
    /// Cards, plus one quiet line when the last attempt failed behind them.
    case cards(note: String?)

    static func resolve(
        module: Module<QuotaSnapshot>,
        providers: [ProviderQuota],
        hasEnabledProviders: Bool
    ) -> QuotaColumnState {
        if case .unavailable(.toolMissing) = module.status { return .toolMissing }
        guard hasEnabledProviders else { return .noProvidersEnabled }
        guard providers.isEmpty else { return .cards(note: failureNote(module)) }
        return .noReadingYet(failureNote(module) ?? "Reading quota windows…")
    }

    /// Wording for a module-level failure.
    ///
    /// Deliberately excludes `module.detail`: raw tool and credential errors stay in the
    /// diagnostics window and never reach the daily dashboard. The closing sentence
    /// follows what is actually on screen, because "showing the previous reading" is a
    /// lie when no reading has ever arrived.
    private static func failureNote(_ module: Module<QuotaSnapshot>) -> String? {
        let fallback = module.value == nil
            ? "No quota windows have been read yet."
            : "Showing the previous reading."
        switch module.status {
        case .fresh, .loading, .unavailable:
            return nil
        case .signedOut:
            return "No provider is signed in. Sign in with the provider's CLI and the next "
                + "refresh will pick it up."
        case let .stale(reason):
            switch reason {
            case .timedOut:
                return "The last refresh took too long and was stopped. " + fallback
            case .toolFailed:
                return "The last refresh did not complete. " + fallback
            case .malformedOutput:
                return "The last refresh could not be read. " + fallback
            case let .unsupportedSchema(observed):
                return "The quota tool reports an output version this build does not understand "
                    + "(version \(observed)). " + fallback
            }
        case let .rateLimited(retryAt):
            guard let retryAt else {
                return "The provider is rate limiting. " + fallback
            }
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return "The provider is rate limiting. Retrying at \(formatter.string(from: retryAt))."
        }
    }
}

/// The quota column: one card per enabled provider.
struct QuotaColumn: View {
    let module: Module<QuotaSnapshot>
    let providers: [ProviderQuota]
    /// Whether anything is configured to be watched at all. Distinct from `providers`
    /// being empty, which also happens while no reading has arrived.
    let hasEnabledProviders: Bool
    let now: Date
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Panel(title: "Model quota") {
            switch QuotaColumnState.resolve(
                module: module, providers: providers, hasEnabledProviders: hasEnabledProviders
            ) {
            case .toolMissing:
                QuietNote(
                    text: "The quota tool is not installed, so no quota windows can be read. "
                        + "System readings are unaffected.",
                    severity: .notable,
                    symbolOverride: "info.circle"
                )
            case .noProvidersEnabled:
                QuietNote(
                    text: "No providers are enabled. Choose which to watch in Settings.",
                    severity: .notable,
                    symbolOverride: "info.circle"
                )
            case let .noReadingYet(note):
                QuietNote(text: note, severity: Severity.module(module.status))
            case let .cards(note):
                VStack(spacing: VitalsTheme.Spacing.element) {
                    ForEach(providers) { provider in
                        ProviderCard(
                            provider: provider,
                            now: now,
                            isStale: module.isShowingStaleValue,
                            isCompact: isCompact
                        )
                    }
                    // A module-level failure gets one quiet line, not a banner, and only after
                    // the retained values have been rendered.
                    if let note {
                        QuietNote(text: note, severity: Severity.module(module.status))
                    }
                }
            }
        }
    }
}

/// One provider: a headline gauge plus a row per window.
struct ProviderCard: View {
    let provider: ProviderQuota
    let now: Date
    let isStale: Bool
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
                header
                switch provider.status {
                case .authRequired:
                    // One quiet line naming where to sign in. No banner, and never a gauge
                    // reading zero - an empty gauge reads as "you are out of quota".
                    QuietNote(
                        text: "Not signed in. Sign in with the \(provider.label) CLI and the next "
                            + "refresh will pick it up.",
                        severity: .notable,
                        symbolOverride: "person.crop.circle.badge.questionmark"
                    )
                default:
                    if provider.windows.isEmpty && provider.credits == nil {
                        QuietNote(text: "No quota windows were returned for \(provider.label).")
                    } else {
                        windowRows
                    }
                }
            }
        }
        .staleValue(isStale)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityHeader)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: VitalsTheme.Spacing.element) {
            if let headline = provider.headlineWindow, !isCompact {
                ZStack {
                    RingGauge(
                        fraction: Double(headline.percentRemaining) / 100,
                        severity: Severity.quotaRemaining(percent: headline.percentRemaining)
                    )
                    VStack(spacing: -1) {
                        Text("\(headline.percentRemaining)")
                            .font(VitalsTheme.number(VitalsTheme.FontSize.gauge, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .monospacedDigit()
                        Text("LEFT")
                            .font(VitalsTheme.label(7))
                            .tracking(1)
                            .foregroundStyle(palette.ink3)
                    }
                }
            }
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.tight) {
                    Text(provider.label)
                        .font(VitalsTheme.text(VitalsTheme.FontSize.cardTitle, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    if let plan = provider.plan {
                        Text(plan)
                            .font(VitalsTheme.label(9))
                            .tracking(VitalsTheme.Tracking.tight)
                            .foregroundStyle(palette.ink3)
                    }
                }
                if let headline = provider.headlineWindow {
                    MicroLabel(text: headline.label)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var windowRows: some View {
        VStack(spacing: VitalsTheme.Spacing.row) {
            ForEach(provider.windows) { window in
                QuotaWindowRow(window: window, now: now, provider: provider.label)
            }
            if let credits = provider.credits {
                CreditsRow(credits: credits, provider: provider.label)
            }
        }
    }

    private var accessibilityHeader: String {
        var parts = [provider.label]
        if let plan = provider.plan { parts.append("plan \(plan)") }
        if provider.status == .authRequired { parts.append("not signed in") }
        if isStale { parts.append("reading is not current") }
        return parts.joined(separator: ", ")
    }
}

/// One quota window: label, reset countdown, percentage, rail.
struct QuotaWindowRow: View {
    let window: QuotaWindow
    let now: Date
    let provider: String

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        let severity = Severity.quotaRemaining(percent: window.percentRemaining)
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.row) {
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                    Text(window.label)
                        .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .medium))
                        .foregroundStyle(palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    // A percentage without a reset time is not a decision, so the two always
                    // travel together - and a window with no reset time omits it rather than
                    // inventing a countdown.
                    if let reset = ResetWording.text(resetsAt: window.resetsAt, now: now) {
                        Text(resetPrefix + reset)
                            .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                            .foregroundStyle(palette.ink4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: VitalsTheme.Spacing.tight)
                HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
                    if let word = severity.word, severity >= .warning {
                        SeverityBadge(severity: severity, text: word)
                    }
                    ValueWithUnit(
                        value: "\(window.percentRemaining)%",
                        unit: "left",
                        size: 14,
                        severity: severity
                    )
                }
            }
            MetricRail(fraction: Double(window.percentRemaining) / 100, severity: severity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    /// A per-model cap is a different resource from the plan's own caps, so it says so.
    private var resetPrefix: String {
        window.kind == .model ? "model cap · " : ""
    }

    private var accessibilityLabel: String {
        var parts = ["\(provider) \(window.label)", "\(window.percentRemaining) percent remaining"]
        if let spoken = ResetWording.accessibilityText(resetsAt: window.resetsAt, now: now) {
            parts.append(spoken)
        } else {
            parts.append("no reset time reported")
        }
        if let word = Severity.quotaRemaining(percent: window.percentRemaining).word {
            parts.append(word)
        }
        return parts.joined(separator: ", ")
    }
}

/// A pay-as-you-go balance. Rendered only when the provider reports one.
struct CreditsRow: View {
    let credits: QuotaCredits
    let provider: String

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.row) {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                Text("Credits")
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .medium))
                    .foregroundStyle(palette.ink2)
                Text("pay-as-you-go balance")
                    .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                    .foregroundStyle(palette.ink4)
            }
            Spacer(minLength: VitalsTheme.Spacing.tight)
            // A zero balance is a fact, not an alarm: a plan-based provider with no credits is
            // working exactly as intended, so this is always calm.
            ValueWithUnit(
                value: value,
                unit: credits.isUnlimited ? nil : credits.unit,
                size: 14
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(provider) credits, \(credits.isUnlimited ? "unlimited" : "\(value) \(credits.unit)")"
        )
    }

    private var value: String {
        if credits.isUnlimited { return "unlimited" }
        return credits.remaining == credits.remaining.rounded()
            ? String(Int(credits.remaining))
            : String(format: "%.2f", credits.remaining)
    }
}
