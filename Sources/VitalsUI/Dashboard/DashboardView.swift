import SwiftUI
import VitalsCore

/// The daily window.
///
/// Answers one question - can I keep working right now, and on what? - then gets out of the
/// way. Two columns at full width, one column when narrow, and a compact strip when
/// narrower still.
public struct DashboardView: View {
    @Bindable var model: VitalsViewModel
    @Environment(\.vitalsPalette) private var palette
    /// The width the columns actually get, measured rather than derived from the window.
    ///
    /// With "Show scroll bars: Always" a `ScrollView` insets its content by the scroller's
    /// width, so sizing fixed columns from the window would overflow by ~15 pt and clip the
    /// trailing edge. Measuring closes that, and keeps the split exact either way.
    @State private var contentWidth: CGFloat = 0

    public init(model: VitalsViewModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { geometry in
            let isTwoColumn = geometry.size.width >= VitalsTheme.Layout.twoColumnMinimumWidth
            let isCompact = geometry.size.width < VitalsTheme.Layout.compactWidth

            VStack(spacing: 0) {
                DashboardHeader(model: model, isCompact: isCompact)
                Rectangle().fill(palette.hairline).frame(height: palette.hairlineWidth)
                ScrollView {
                    Group {
                        if model.isShowingSetup {
                            FirstRunView(model: model, isCompact: isCompact)
                        } else {
                            content(
                                isTwoColumn: isTwoColumn,
                                isCompact: isCompact,
                                contentWidth: DashboardView.resolvedContentWidth(
                                    measured: contentWidth,
                                    windowWidth: geometry.size.width
                                )
                            )
                        }
                    }
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: ContentWidthKey.self, value: proxy.size.width
                            )
                        }
                    )
                    .padding(VitalsTheme.Spacing.panel)
                }
                .onPreferenceChange(ContentWidthKey.self) { contentWidth = $0 }
                // Horizontal scrolling is never correct here: the layout reflows instead.
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(palette.background)
        .frame(
            minWidth: VitalsTheme.Layout.windowMinimumWidth,
            minHeight: VitalsTheme.Layout.windowMinimumHeight
        )
        .onAppear { LaunchMetric.reportFirstPaint() }
        // Sampling follows real visibility - closed, minimised, occluded, or app-hidden all
        // stop it - so an unobserved window genuinely costs nothing.
        .reportsWindowVisibility(id: VitalsWindow.dashboard.rawValue, to: model)
    }

    @ViewBuilder
    private func content(isTwoColumn: Bool, isCompact: Bool, contentWidth: CGFloat) -> some View {
        let quota = QuotaColumn(
            module: model.quotaModule,
            providers: model.providerCards,
            hasEnabledProviders: model.hasEnabledProviders,
            now: model.now,
            isCompact: isCompact
        )
        let system = SystemColumn(
            module: model.systemModule,
            isCompact: isCompact,
            criticalDisk: model.criticalDisk
        )

        if isTwoColumn {
            let widths = DashboardView.columnWidths(forContentWidth: contentWidth)
            HStack(alignment: .top, spacing: VitalsTheme.Spacing.panel) {
                // The trailing spacers matter. The two columns are rarely the same height, and
                // without somewhere for the slack to go SwiftUI distributes it *inside* the
                // shorter column's panels - which silently stretched rows apart and pushed the
                // last system row out of view.
                VStack(spacing: VitalsTheme.Spacing.panel) {
                    quota
                    Spacer(minLength: 0)
                }
                .frame(width: widths.quota, alignment: .top)
                VStack(spacing: VitalsTheme.Spacing.panel) {
                    system
                    Spacer(minLength: 0)
                }
                .frame(width: widths.system, alignment: .top)
            }
            // The two fixed widths already fill the row exactly; this keeps the pair pinned to
            // the leading edge rather than centred if a rounding remainder ever appears.
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: VitalsTheme.Spacing.panel) {
                quota
                system
                Spacer(minLength: 0)
            }
        }
    }

    /// The width to split, from the measurement and the live window together.
    ///
    /// The measurement lags the geometry by one layout pass, so during a continuous shrink drag
    /// the previous, larger value would size fixed columns wider than the window they now sit
    /// in - one frame of trailing content past the edge. The window less its two insets is the
    /// hard ceiling: a permanent scroll bar can only make the real content *narrower* than that,
    /// which is the case the measurement exists to catch, so taking the smaller of the two keeps
    /// the scroll-bar correction and makes a stale measurement unable to overflow. It is also
    /// what makes the first frame correct, before any measurement has landed.
    static func resolvedContentWidth(measured: CGFloat, windowWidth: CGFloat) -> CGFloat {
        let ceiling = max(0, windowWidth - VitalsTheme.Spacing.panel * 2)
        guard measured > 0 else { return ceiling }
        return min(measured, ceiling)
    }

    /// The exact 60/40 split, measured on the width the columns actually get: the content width
    /// inside the window's insets, less the gap between the columns. Splitting the *window*
    /// instead would put the insets and the gap inside the ratio and quietly make it something
    /// other than 60/40.
    ///
    /// Returned as a pair, and computed here rather than inline, so the arithmetic is testable
    /// without rendering anything.
    static func columnWidths(forContentWidth width: CGFloat) -> (quota: CGFloat, system: CGFloat) {
        let available = max(0, width - VitalsTheme.Spacing.panel)
        return (
            quota: available * VitalsTheme.Layout.quotaColumnFraction,
            system: available * VitalsTheme.Layout.systemColumnFraction
        )
    }
}

/// Carries the scrollable content's real width up to the dashboard.
private struct ContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The window header: wordmark, the one freshness readout, and the controls.
struct DashboardHeader: View {
    @Bindable var model: VitalsViewModel
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: VitalsTheme.Spacing.row) {
            VitalsMark()
            if !isCompact {
                Text("Computer Vitals")
                    .font(VitalsTheme.text(16, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .tracking(0.3)
            }
            Spacer(minLength: VitalsTheme.Spacing.row)
            FreshnessReadout(freshness: model.freshness, isCompact: isCompact)
            RefreshButton(model: model)
        }
        .padding(.horizontal, VitalsTheme.Spacing.panel)
        .padding(.vertical, VitalsTheme.Spacing.row)
        .background(palette.background)
    }
}

/// Freshness, stated exactly once for the whole dashboard.
///
/// Replaces per-card timestamps. It turns amber and names the age when anything on screen
/// is not current, which is how a retained value is prevented from reading as live.
struct FreshnessReadout: View {
    let freshness: Freshness
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let severity = Severity.freshness(freshness)
        let style = severity.style(palette: palette, differentiateWithoutColor: differentiateWithoutColor)
        HStack(spacing: ControlMetrics.iconLabelGap) {
            if style.showsSymbol {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: VitalsTheme.FontSize.caption, weight: .medium))
                    .accessibilityHidden(true)
            }
            Text(isCompact ? compactText : freshness.summary)
                .font(VitalsTheme.label(VitalsTheme.FontSize.caption))
                .tracking(0.6)
                .monospacedDigit()
        }
        .foregroundStyle(severity == .calm ? palette.ink3 : style.tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Data freshness")
        .accessibilityValue(freshness.accessibilitySummary)
    }

    private var compactText: String {
        freshness.systemAge.map { Freshness.relative($0) } ?? "…"
    }
}

/// Manual refresh. Disabled while the manual floor is in force, and it shows the countdown
/// rather than silently doing nothing.
///
/// A rate-limit backoff deliberately does not reach this control. The press re-reads the
/// whole machine, and no provider's rate limit makes a local reading unsafe to take; the
/// quota query alone waits the backoff out, and the affected card is the thing that says so.
struct RefreshButton: View {
    @Bindable var model: VitalsViewModel

    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            HStack(spacing: ControlMetrics.iconLabelGap) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: ControlMetrics.iconSize, weight: .medium))
                if !model.manualRefreshAvailable, model.manualRefreshCountdown > 0 {
                    Text("\(model.manualRefreshCountdown)s")
                        .font(VitalsTheme.number(VitalsTheme.FontSize.caption))
                        .monospacedDigit()
                }
            }
        }
        .vitalsButton(.quiet)
        .disabled(!isEnabled)
        // No keyboard shortcut here on purpose: the Refresh menu item owns Command-R, and a
        // second responder for one chord means neither reliably wins.
        .help(helpText)
        .accessibilityLabel("Refresh")
        .accessibilityValue(helpText)
    }

    private var isEnabled: Bool { model.manualRefreshAvailable && !model.isRefreshing }

    private var helpText: String {
        if model.isRefreshing { return "Refreshing…" }
        if !model.manualRefreshAvailable {
            return "Available again in \(model.manualRefreshCountdown) seconds (Command-R). "
                + "Refreshing too often makes the provider rate limit, which loses the live reading."
        }
        return "Refresh now (Command-R)"
    }
}

/// The wordmark glyph: an original mark, the same pulse trace as the application icon.
struct VitalsMark: View {
    var size: CGFloat = 19

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        let accent = palette.accent
        Canvas { context, canvasSize in
            var path = Path()
            let midY = canvasSize.height / 2
            let unit = canvasSize.width / 10
            path.move(to: CGPoint(x: 0, y: midY))
            path.addLine(to: CGPoint(x: unit * 2.6, y: midY))
            path.addLine(to: CGPoint(x: unit * 3.8, y: midY - canvasSize.height * 0.36))
            path.addLine(to: CGPoint(x: unit * 5.2, y: midY + canvasSize.height * 0.30))
            path.addLine(to: CGPoint(x: unit * 6.4, y: midY))
            path.addLine(to: CGPoint(x: canvasSize.width, y: midY))
            context.stroke(
                path,
                with: .color(accent),
                style: StrokeStyle(lineWidth: max(1.4, canvasSize.height * 0.11), lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
