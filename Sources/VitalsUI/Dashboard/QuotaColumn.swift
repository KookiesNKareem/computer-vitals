import SwiftUI
import VitalsCore

/// The quota column: one card per enabled provider.
struct QuotaColumn: View {
    let module: Module<QuotaSnapshot>
    let providers: [ProviderQuota]
    let now: Date
    let isCompact: Bool

    var body: some View {
        Panel(title: "Model quota") {
            switch module.status {
            case .unavailable(.toolMissing):
                // The whole column collapses to a hint. System health is untouched.
                QuietNote(
                    text: "The quota tool is not installed, so no quota windows can be read. "
                        + "System readings below are unaffected.",
                    symbol: "info.circle"
                )
            case .loading where providers.isEmpty:
                QuietNote(text: "Reading quota windows…")
            default:
                if providers.isEmpty {
                    QuietNote(
                        text: "No providers are enabled. Choose which to watch in Settings.",
                        symbol: "info.circle"
                    )
                } else {
                    VStack(spacing: 12) {
                        ForEach(providers) { provider in
                            ProviderCard(
                                provider: provider,
                                now: now,
                                isStale: module.isShowingStaleValue,
                                isCompact: isCompact
                            )
                        }
                        // A module-level failure gets one quiet line, not a banner, and only
                        // after the retained values have been rendered.
                        if let note = moduleNote {
                            QuietNote(text: note, color: VitalsTheme.warn, symbol: "clock.arrow.circlepath")
                        }
                    }
                }
            }
        }
    }

    /// Wording for a module-level failure.
    ///
    /// Deliberately does not include `module.detail`: raw tool and credential errors stay
    /// in the diagnostics window, never the daily dashboard.
    private var moduleNote: String? {
        switch module.status {
        case .fresh, .loading:
            return nil
        case let .stale(reason):
            switch reason {
            case .timedOut:
                return "The last refresh took too long and was stopped. Showing the previous reading."
            case .toolFailed:
                return "The last refresh did not complete. Showing the previous reading."
            case .malformedOutput:
                return "The last refresh could not be read. Showing the previous reading."
            case let .unsupportedSchema(observed):
                return "The quota tool reports an output version this build does not understand "
                    + "(version \(observed)). Showing the previous reading."
            }
        case let .rateLimited(retryAt):
            if let retryAt {
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                return "The provider is rate limiting. Retrying at \(formatter.string(from: retryAt))."
            }
            return "The provider is rate limiting. Showing the previous reading."
        case .signedOut:
            return nil
        case .unavailable:
            return nil
        }
    }
}

/// One provider: a headline gauge plus a row per window.
struct ProviderCard: View {
    let provider: ProviderQuota
    let now: Date
    let isStale: Bool
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            switch provider.status {
            case .authRequired:
                // One quiet line naming the provider's own sign-in path. No banner, and never
                // a gauge reading zero - an empty gauge reads as "you are out of quota".
                QuietNote(
                    text: "Not signed in. Sign in with the \(provider.label) CLI and the next "
                        + "refresh will pick it up.",
                    symbol: "person.crop.circle.badge.questionmark"
                )
            case .failed where provider.windows.isEmpty:
                QuietNote(text: "No quota windows were returned for \(provider.label).", symbol: "info.circle")
            default:
                if provider.windows.isEmpty && provider.credits == nil {
                    QuietNote(text: "No quota windows were returned for \(provider.label).")
                } else {
                    windowRows
                }
            }
        }
        .padding(11)
        .background(
            VitalsTheme.panelRaised, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 2)
        )
        .staleValue(isStale)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityHeader)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            if let headline = provider.headlineWindow, !isCompact {
                ZStack {
                    RingGauge(
                        fraction: Double(headline.percentRemaining) / 100,
                        color: VitalsTheme.remainingColor(percent: headline.percentRemaining),
                        diameter: 62
                    )
                    VStack(spacing: -1) {
                        Text("\(headline.percentRemaining)")
                            .font(VitalsTheme.number(19, weight: .semibold))
                            .foregroundStyle(VitalsTheme.ink)
                            .monospacedDigit()
                        Text("LEFT")
                            .font(VitalsTheme.label(7))
                            .tracking(1)
                            .foregroundStyle(VitalsTheme.ink3)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(provider.label)
                        .font(VitalsTheme.text(15, weight: .semibold))
                        .foregroundStyle(VitalsTheme.ink)
                    if let plan = provider.plan {
                        Text(plan)
                            .font(VitalsTheme.label(9))
                            .tracking(0.8)
                            .foregroundStyle(VitalsTheme.ink3)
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
        VStack(spacing: 9) {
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

    var body: some View {
        let color = VitalsTheme.remainingColor(percent: window.percentRemaining)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(window.label)
                        .font(VitalsTheme.text(12, weight: .medium))
                        .foregroundStyle(VitalsTheme.ink2)
                    // A percentage without a reset time is not a decision, so the two always
                    // travel together - and a window with no reset time simply omits it
                    // rather than inventing a countdown.
                    if let reset = ResetWording.text(resetsAt: window.resetsAt, now: now) {
                        Text(resetPrefix + reset)
                            .font(VitalsTheme.text(10))
                            .foregroundStyle(VitalsTheme.ink4)
                    }
                }
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(window.percentRemaining)%")
                        .font(VitalsTheme.number(14, weight: .semibold))
                        .foregroundStyle(color)
                        .monospacedDigit()
                    Text("left")
                        .font(VitalsTheme.label(8))
                        .foregroundStyle(VitalsTheme.ink4)
                }
            }
            MetricRail(fraction: Double(window.percentRemaining) / 100, color: color)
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
        return parts.joined(separator: ", ")
    }
}

/// A pay-as-you-go balance. Rendered only when the provider reports one.
struct CreditsRow: View {
    let credits: QuotaCredits
    let provider: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Credits")
                    .font(VitalsTheme.text(12, weight: .medium))
                    .foregroundStyle(VitalsTheme.ink2)
                Text("pay-as-you-go balance")
                    .font(VitalsTheme.text(10))
                    .foregroundStyle(VitalsTheme.ink4)
            }
            Spacer(minLength: 4)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(VitalsTheme.number(14, weight: .semibold))
                    .foregroundStyle(credits.isUnlimited ? VitalsTheme.brand : balanceColor)
                    .monospacedDigit()
                Text(credits.isUnlimited ? "" : credits.unit)
                    .font(VitalsTheme.label(8))
                    .foregroundStyle(VitalsTheme.ink4)
            }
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

    /// A zero balance is a fact, not an alarm: a plan-based provider with no credits is
    /// working exactly as intended.
    private var balanceColor: Color {
        VitalsTheme.ink
    }
}
