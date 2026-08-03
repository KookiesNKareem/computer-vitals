import SwiftUI
import VitalsCore

enum SignInRequiredMark {
    static let symbolName = "person.crop.circle.badge.questionmark"
}

/// The word a window carries when its own figure is not something to decide on.
///
/// Separate from `NotCurrentMark`, which says a reading is old. This one says the reading
/// may be wrong, which is a different warning and must not borrow the other's wording.
enum UntrustedWindowMark {
    static let label = "unverified"
    static let spoken = "unverified"
}

struct QuotaModuleNoteStyle: Equatable {
    let severity: Severity
    let symbol: String?

    static func resolve(_ status: ModuleStatus) -> QuotaModuleNoteStyle {
        QuotaModuleNoteStyle(
            severity: Severity.module(status),
            symbol: status == .signedOut ? SignInRequiredMark.symbolName : nil
        )
    }
}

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
    /// The last refresh succeeded and returned nothing for the enabled providers. A
    /// separate sentence from the one above, because "still reading" is untrue once an
    /// attempt has completed - and it would never stop being shown.
    case noWindowsReturned(String)
    /// Cards, plus one quiet line when the last attempt failed behind them.
    case cards(note: String?)

    static func resolve(
        module: Module<QuotaSnapshot>,
        providers: [ProviderQuota],
        hasEnabledProviders: Bool
    ) -> QuotaColumnState {
        if case .unavailable(.toolMissing) = module.status { return .toolMissing }
        guard hasEnabledProviders else { return .noProvidersEnabled }
        guard providers.isEmpty else { return .cards(note: combinedNote(module)) }
        if let note = failureNote(module) { return .noReadingYet(note) }
        // The attempt landed and answered with nothing about the providers being watched -
        // a renamed or dropped provider in the tool's output looks exactly like this, and so
        // does a tool that omits a provider it could not authenticate. Those cannot be told
        // apart from here, so the sign-in route is offered as a condition the reader can
        // check rather than asserted as the cause.
        if module.status.isFresh {
            // A newer schema is the likeliest explanation for a clean run that named
            // nothing, so it leads when it applies.
            let cause = newerSchemaNote(module)
                ?? "If you are not signed in to a provider's CLI, sign in and the next "
                    + "refresh will pick it up."
            return .noWindowsReturned(
                "The last refresh completed but returned no quota windows for the providers you "
                    + "enabled. " + cause
            )
        }
        return .noReadingYet("Reading quota windows…")
    }

    /// The failure line and the newer-schema line are independent - a newer tool can be
    /// read successfully, and a familiar one can fail - so both can apply at once.
    private static func combinedNote(_ module: Module<QuotaSnapshot>) -> String? {
        let parts = [newerSchemaNote(module), failureNote(module)].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Said when the tool's output is newer than this build was written against.
    ///
    /// The figures are shown rather than withheld: the decoder ignores fields it does not
    /// know, so a newer payload usually reads fine, and refusing it would blank the column
    /// until someone shipped a new build. What the reader is owed is that the app cannot
    /// vouch for having understood all of it.
    private static func newerSchemaNote(_ module: Module<QuotaSnapshot>) -> String? {
        guard let observed = module.value?.schemaVersion,
              observed > QuotaParser.maximumSupportedSchemaVersion
        else { return nil }
        return "The quota tool reports output version \(observed); this build was written for "
            + "version \(QuotaParser.maximumSupportedSchemaVersion). Anything it added is not "
            + "shown."
    }

    /// Wording for a module-level failure.
    ///
    /// Deliberately excludes `module.detail`: raw tool and credential errors never reach the
    /// daily dashboard, and no line here sends the reader to a window that does not carry
    /// them either. The closing sentence follows what is actually on screen, because
    /// "showing the previous reading" is a lie when no reading has ever arrived.
    private static func failureNote(_ module: Module<QuotaSnapshot>) -> String? {
        let fallback = module.value == nil
            ? "No quota windows have been read yet."
            : "Showing the previous reading."
        switch module.status {
        case .fresh, .loading, .unavailable:
            return nil
        case .signedOut:
            // Being signed out is not a failed reading, so the "no quota windows have been
            // read yet" half of the fallback would be noise next to the line that already
            // says why. A retained reading behind it still has to be named.
            return "No provider is signed in. Sign in with the provider's CLI and the next "
                + "refresh will pick it up."
                + (module.value == nil ? "" : " Showing the previous reading.")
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
            // The closing sentence is not optional just because there is a retry time to
            // name: whether anything is behind the line is the reader's actual question.
            return "The provider is rate limiting. Retrying at "
                + "\(formatter.string(from: retryAt)). " + fallback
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
        let moduleNoteStyle = QuotaModuleNoteStyle.resolve(module.status)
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
                // Signed out is the one status here that resolves to `notable`, which draws
                // no symbol of its own - leaving the only informational state in the panel
                // without the shape its siblings all have. It gets the same symbol the
                // per-provider signed-out line uses, because it is the same state.
                QuietNote(
                    text: note,
                    severity: moduleNoteStyle.severity,
                    symbolOverride: moduleNoteStyle.symbol
                )
            case let .noWindowsReturned(note):
                QuietNote(text: note, severity: .notable, symbolOverride: "info.circle")
            case let .cards(note):
                // Leading, like everything else in the panel. Centred, the module's own
                // line sat visibly off-axis from the cards it belongs to.
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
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
                        QuietNote(
                            text: note,
                            severity: moduleNoteStyle.severity,
                            symbolOverride: moduleNoteStyle.symbol
                        )
                    }
                }
            }
        }
    }
}

/// The one line a provider's own reported status earns.
///
/// A provider can report trouble inside a run that exited zero, which leaves the module
/// fresh - correctly, because the other provider's reading is genuinely live. Without this,
/// the affected card renders its retained percentages in exactly the same treatment as a
/// current reading, which is the single thing the module design exists to prevent. A pure
/// value, so the wording is pinned by a test rather than buried in a view body.
struct ProviderStatusNote: Equatable {
    let text: String
    let severity: Severity
    /// Overrides the severity's own symbol where a more specific one reads better.
    let symbol: String?
    /// The phrase the card's accessibility label appends, so the status is spoken too.
    let spoken: String

    static func resolve(
        status: QuotaProviderStatus,
        label: String,
        hasReading: Bool,
        remedy: QuotaRemedy? = nil
    ) -> ProviderStatusNote? {
        // The closing sentence follows what is actually on screen: "showing the previous
        // reading" is a lie when there is nothing behind the line.
        let retained = hasReading ? " Showing its previous reading." : ""
        let severity = Severity.providerStatus(status)
        switch status {
        case .fresh:
            return nil
        case .authRequired:
            // A withheld Keychain grant reaches us as the same `auth_required` a missing
            // credential does, and the two need opposite actions. Signing in again does
            // nothing for a credential that is already there and merely unreadable, so
            // when the tool names that reason the card names the grant instead.
            if case let .keychainAccessRequired(command) = remedy {
                return ProviderStatusNote(
                    text: "\(label) is signed in, but macOS is withholding Keychain access. "
                        + "Run `\(command)` once and approve it; the next refresh will pick "
                        + "it up.",
                    severity: severity,
                    symbol: SignInRequiredMark.symbolName,
                    spoken: "needs Keychain access"
                )
            }
            return ProviderStatusNote(
                text: "Not signed in. Sign in with the \(label) CLI and the next refresh will "
                    + "pick it up.",
                severity: severity,
                symbol: SignInRequiredMark.symbolName,
                spoken: "not signed in"
            )
        case .stale:
            return ProviderStatusNote(
                text: "\(label) did not refresh just now." + retained,
                severity: severity,
                symbol: nil,
                spoken: "did not refresh"
            )
        case .rateLimited:
            return ProviderStatusNote(
                text: "\(label) is rate limiting." + retained,
                severity: severity,
                symbol: nil,
                spoken: "rate limited"
            )
        case .failed:
            return ProviderStatusNote(
                text: "\(label)'s quota could not be read." + retained,
                severity: severity,
                symbol: nil,
                spoken: "could not be read"
            )
        case .unattested:
            // Deliberately not "could not be read": it was read, and saying otherwise
            // would discredit figures that are probably fine. What is missing is the
            // tool's word on them, and that is all the line claims.
            return ProviderStatusNote(
                text: "\(label) returned these figures without saying how current they are.",
                severity: severity,
                symbol: nil,
                spoken: "not vouched for"
            )
        }
    }
}

/// What one card is allowed to put on screen, and whether it has to be marked.
///
/// Resolved once, because the headline gauge and the window rows were two separate gates on
/// the same question: a signed-out provider whose last-known windows were still carried drew
/// a live-looking ring directly above the line saying it was signed out. One value decides
/// for every figure on the card, and a test can pin it.
struct ProviderCardDisplay: Equatable {
    /// Whether any figure at all - the gauge as much as the rows - may be drawn.
    let showsReading: Bool
    /// Whether what the card shows must carry the not-current treatment.
    let marksReadingNotCurrent: Bool

    static func resolve(
        status: QuotaProviderStatus,
        hasReading: Bool,
        moduleIsStale: Bool
    ) -> ProviderCardDisplay {
        // A signed-out provider shows no figure: a gauge reading zero says "you are out of
        // quota", and a retained one says a balance the tool no longer stands behind.
        let showsReading = hasReading && status != .authRequired
        return ProviderCardDisplay(
            showsReading: showsReading,
            marksReadingNotCurrent: showsReading && (moduleIsStale || status != .fresh)
        )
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
                if showsReading { windowRows }
                // One quiet line, after the values, never a banner.
                if let note = statusNote {
                    QuietNote(text: note.text, severity: note.severity, symbolOverride: note.symbol)
                } else if !showsReading {
                    QuietNote(text: "No quota windows were returned for \(provider.label).")
                }
            }
        }
        // A per-provider problem does not make the module stale, so the card has to mark its
        // own retained numbers: nothing else on screen would say they are not current.
        .marksReadingNotCurrent(
            display.marksReadingNotCurrent, cornerRadius: VitalsTheme.Layout.cardCorner
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityHeader)
    }

    private var hasReading: Bool { !provider.windows.isEmpty || provider.credits != nil }

    private var display: ProviderCardDisplay {
        ProviderCardDisplay.resolve(
            status: provider.status, hasReading: hasReading, moduleIsStale: isStale
        )
    }

    private var showsReading: Bool { display.showsReading }

    private var statusNote: ProviderStatusNote? {
        ProviderStatusNote.resolve(
            status: provider.status,
            label: provider.label,
            hasReading: hasReading,
            remedy: provider.remedy
        )
    }

    /// The badge sits on the title line when there is room for it and drops to a line of its
    /// own when there is not.
    ///
    /// Measured rather than switched on `isCompact`: the card is laid out in the *column*,
    /// which is 60% of the window, so a window well above the compact threshold still hands
    /// this row a width the badge cannot share. Left on the title line there, it squeezed
    /// the provider's own name into a mid-word wrap - "Co / dex".
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            titleRow(showsBadgeInline: true)
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
                titleRow(showsBadgeInline: false)
                if display.marksReadingNotCurrent { NotCurrentBadge() }
            }
        }
    }

    private func titleRow(showsBadgeInline: Bool) -> some View {
        HStack(alignment: .center, spacing: VitalsTheme.Spacing.element) {
            if showsReading, let headline = provider.headlineWindow, !isCompact {
                ZStack {
                    RingGauge(
                        fraction: Double(headline.percentRemaining) / 100,
                        severity: Severity.quotaRemaining(percent: headline.percentRemaining)
                    )
                    VStack(spacing: -1) {
                        Text("\(headline.percentRemaining)")
                            .font(VitalsTheme.number(VitalsTheme.FontSize.gauge, weight: .medium))
                            .foregroundStyle(palette.ink)
                            .monospacedDigit()
                        Text("LEFT")
                            .font(VitalsTheme.label(9))
                            .tracking(1)
                            .foregroundStyle(palette.ink3)
                    }
                }
            }
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.tight) {
                    Text(provider.label)
                        .font(VitalsTheme.text(VitalsTheme.FontSize.cardTitle, weight: .medium))
                        .foregroundStyle(palette.ink)
                    if let plan = provider.plan {
                        Text(plan)
                            .font(VitalsTheme.label(VitalsTheme.FontSize.micro))
                            .tracking(VitalsTheme.Tracking.tight)
                            .foregroundStyle(palette.ink3)
                    }
                }
                if showsReading, let headline = provider.headlineWindow {
                    MicroLabel(text: headline.label)
                }
            }
            Spacer(minLength: VitalsTheme.Spacing.tight)
            // The words for the marker rule. The module can be fresh while this one provider
            // is not, in which case nothing else on screen - not even the header's freshness
            // readout - would say so.
            if display.marksReadingNotCurrent, showsBadgeInline { NotCurrentBadge() }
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
            // A window the tool sent and this card cannot draw is otherwise indistinguishable
            // from a window that does not exist, which quietly understates what is capped.
            if let omitted = omittedWindowsNote {
                QuietNote(text: omitted, severity: .notable, symbolOverride: "info.circle")
            }
        }
    }

    private var omittedWindowsNote: String? {
        let count = provider.unreadableWindowCount
        guard count > 0 else { return nil }
        return count == 1
            ? "One more window was reported without a usable percentage and is not shown."
            : "\(count) more windows were reported without a usable percentage and are not shown."
    }

    /// Internal rather than private so a test can read the sentence VoiceOver is given.
    var accessibilityHeader: String {
        var parts = [provider.label]
        if let plan = provider.plan { parts.append("plan \(plan)") }
        if let note = statusNote { parts.append(note.spoken) }
        if display.marksReadingNotCurrent { parts.append(NotCurrentMark.spoken) }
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
                        .font(VitalsTheme.text(VitalsTheme.FontSize.body))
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
                    // The figure is still drawn - it is the only one the reader has - but a
                    // number the tool will not stand behind must not sit here looking exactly
                    // like one it will.
                    if !window.isTrusted {
                        SeverityBadge(severity: .warning, text: UntrustedWindowMark.label)
                    }
                    if let word = severity.word, severity >= .warning {
                        SeverityBadge(severity: severity, text: word)
                    }
                    ValueWithUnit(
                        value: "\(window.percentRemaining)%",
                        unit: "left",
                        size: VitalsTheme.FontSize.rowValue,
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
        // Spoken as well as drawn: a badge is not a warning to anyone who cannot see it.
        if !window.isTrusted { parts.append(UntrustedWindowMark.spoken) }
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
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body))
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
                size: VitalsTheme.FontSize.rowValue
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
