import SwiftUI
import VitalsCore

/// The daily window.
///
/// Answers one question - can I keep working right now, and on what? - then gets out of the
/// way. Two columns at full width, one column when narrow, and a compact strip when
/// narrower still.
public struct DashboardView: View {
    @Bindable var model: VitalsViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.vitalsPalette) private var palette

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
                            content(isTwoColumn: isTwoColumn, isCompact: isCompact)
                        }
                    }
                    .padding(VitalsTheme.Spacing.panel)
                }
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
    private func content(isTwoColumn: Bool, isCompact: Bool) -> some View {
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
        let processes = ProcessPanel(
            groups: model.processGroups(limit: isCompact ? 4 : 5),
            hasSurvey: model.systemMetrics != nil,
            report: model.suspicionReport,
            headline: model.headlineSuspicion,
            sortOrder: $model.preferences.processSortOrder,
            isCompact: isCompact,
            coreCount: model.systemMetrics?.topology.logicalCores ?? 0,
            onOpenDiagnostics: { openWindow(id: VitalsWindow.diagnostics.rawValue) }
        )

        if isTwoColumn {
            HStack(alignment: .top, spacing: VitalsTheme.Spacing.panel) {
                // The trailing spacers matter. The two columns are rarely the same height, and
                // without somewhere for the slack to go SwiftUI distributes it *inside* the
                // shorter column's panels - which silently stretched the process rows apart and
                // pushed the last system row out of view.
                VStack(spacing: VitalsTheme.Spacing.panel) {
                    quota
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .top)
                VStack(spacing: VitalsTheme.Spacing.panel) {
                    system
                    processes
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        } else {
            VStack(spacing: VitalsTheme.Spacing.panel) {
                quota
                system
                processes
                Spacer(minLength: 0)
            }
        }
    }
}

/// The window header: wordmark, the one freshness readout, and the controls.
struct DashboardHeader: View {
    @Bindable var model: VitalsViewModel
    let isCompact: Bool

    @Environment(\.openWindow) private var openWindow
    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: VitalsTheme.Spacing.row) {
            VitalsMark()
            if !isCompact {
                Text("Computer Vitals")
                    .font(VitalsTheme.text(13, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .tracking(0.3)
            }
            Spacer(minLength: VitalsTheme.Spacing.row)
            FreshnessReadout(freshness: model.freshness, isCompact: isCompact)
            RefreshButton(model: model)
            Button {
                openWindow(id: VitalsWindow.diagnostics.rawValue)
            } label: {
                ControlLabel(title: "Diagnostics", systemImage: "list.bullet.rectangle", showsTitle: false)
            }
            .vitalsButton(.icon)
            // No keyboard shortcut here on purpose. The diagnostics scene owns Cmd-D, which puts
            // it in the Window menu where it is discoverable; a button claiming the same chord
            // gives two responders for one shortcut and neither reliably wins.
            .help("Open diagnostics (Command-D)")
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
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
            Text(isCompact ? compactText : freshness.summary)
                .font(VitalsTheme.label(9))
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
                    .font(.system(size: ControlMetrics.iconSize, weight: .semibold))
                if !model.manualRefreshAvailable, model.manualRefreshCountdown > 0 {
                    Text("\(model.manualRefreshCountdown)s")
                        .font(VitalsTheme.number(10))
                        .monospacedDigit()
                }
            }
        }
        .vitalsButton(.quiet)
        .disabled(!isEnabled)
        // No keyboard shortcut here on purpose, for the same reason the diagnostics button
        // declares none: the Refresh menu item owns Command-R, and a second responder for one
        // chord means neither reliably wins.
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
    var size: CGFloat = 16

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
