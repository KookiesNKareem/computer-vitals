import SwiftUI
import VitalsCore

/// The daily window.
///
/// Answers one question - can I keep working right now, and on what? - then gets out of
/// the way. Two columns at full width, one column when narrow, and a compact strip when
/// narrower still.
public struct DashboardView: View {
    @Bindable var model: VitalsViewModel
    @Environment(\.openWindow) private var openWindow

    public init(model: VitalsViewModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { geometry in
            let isTwoColumn = geometry.size.width >= VitalsTheme.Layout.twoColumnMinimumWidth
            let isCompact = geometry.size.width < VitalsTheme.Layout.compactWidth

            VStack(spacing: 0) {
                DashboardHeader(model: model, isCompact: isCompact)
                Divider().overlay(VitalsTheme.hairline)
                ScrollView {
                    if model.isShowingSetup {
                        FirstRunView(model: model, isCompact: isCompact)
                            .padding(VitalsTheme.Layout.gutter)
                    } else {
                        content(isTwoColumn: isTwoColumn, isCompact: isCompact)
                            .padding(VitalsTheme.Layout.gutter)
                    }
                }
            }
        }
        .background(VitalsTheme.background)
        .frame(
            minWidth: VitalsTheme.Layout.windowMinimumWidth,
            minHeight: VitalsTheme.Layout.windowMinimumHeight
        )
        // Sampling follows visibility, so an unobserved window costs nothing.
        .onAppear { model.startObserving() }
        .onDisappear { model.stopObserving() }
    }

    @ViewBuilder
    private func content(isTwoColumn: Bool, isCompact: Bool) -> some View {
        let quota = QuotaColumn(
            module: model.vitals.quota,
            providers: model.providerCards,
            now: model.now,
            isCompact: isCompact
        )
        let system = SystemColumn(
            module: model.vitals.system,
            isCompact: isCompact,
            criticalDisk: model.criticalDisk
        )
        let processes = ProcessPanel(
            survey: model.systemMetrics?.processes,
            report: model.suspicionReport,
            headline: model.headlineSuspicion,
            sortOrder: $model.preferences.processSortOrder,
            rowLimit: isCompact ? 4 : 6,
            isCompact: isCompact,
            coreCount: model.systemMetrics?.topology.logicalCores ?? 0,
            onOpenDiagnostics: { openWindow(id: VitalsWindow.diagnostics.rawValue) }
        )

        if isTwoColumn {
            HStack(alignment: .top, spacing: VitalsTheme.Layout.gutter) {
                quota.frame(maxWidth: .infinity, alignment: .top)
                VStack(spacing: VitalsTheme.Layout.gutter) {
                    system
                    processes
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        } else {
            VStack(spacing: VitalsTheme.Layout.gutter) {
                quota
                system
                processes
            }
        }
    }
}

/// The window header: wordmark, the one freshness readout, and the controls.
struct DashboardHeader: View {
    @Bindable var model: VitalsViewModel
    let isCompact: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VitalsMark()
            if !isCompact {
                Text("Computer Vitals")
                    .font(VitalsTheme.text(13, weight: .semibold))
                    .foregroundStyle(VitalsTheme.ink)
                    .tracking(0.3)
            }
            Spacer(minLength: 8)
            FreshnessReadout(freshness: model.freshness, isCompact: isCompact)
            RefreshButton(model: model)
            if !isCompact {
                Button {
                    openWindow(id: VitalsWindow.diagnostics.rawValue)
                } label: {
                    Image(systemName: "list.bullet.rectangle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(VitalsTheme.ink3)
                .help("Open diagnostics")
                .accessibilityLabel("Open diagnostics")
                .keyboardShortcut("d", modifiers: .command)
            }
        }
        .padding(.horizontal, VitalsTheme.Layout.gutter)
        .padding(.vertical, 9)
        .background(VitalsTheme.background)
    }
}

/// Freshness, stated exactly once for the whole dashboard.
///
/// Replaces per-card timestamps. It turns amber and names the age when anything on
/// screen is not current, which is how a retained value is prevented from reading as
/// live.
struct FreshnessReadout: View {
    let freshness: Freshness
    let isCompact: Bool

    var body: some View {
        HStack(spacing: 5) {
            if freshness.isDegraded {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
            Text(isCompact ? compactText : freshness.summary)
                .font(VitalsTheme.label(9))
                .tracking(0.6)
                .monospacedDigit()
        }
        .foregroundStyle(freshness.isDegraded ? VitalsTheme.warn : VitalsTheme.ink3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Data freshness")
        .accessibilityValue(freshness.accessibilitySummary)
    }

    private var compactText: String {
        freshness.systemAge.map { Freshness.relative($0) } ?? "…"
    }
}

/// Manual refresh. Disabled while the per-provider floor is in force, and it shows the
/// countdown rather than silently doing nothing.
struct RefreshButton: View {
    @Bindable var model: VitalsViewModel

    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                if !model.manualRefreshAvailable, model.manualRefreshCountdown > 0 {
                    Text("\(model.manualRefreshCountdown)s")
                        .font(VitalsTheme.number(10))
                        .monospacedDigit()
                }
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isEnabled ? VitalsTheme.ink3 : VitalsTheme.ink4)
        .disabled(!isEnabled)
        .help(helpText)
        .accessibilityLabel("Refresh")
        .accessibilityValue(helpText)
        .keyboardShortcut("r", modifiers: .command)
    }

    private var isEnabled: Bool { model.manualRefreshAvailable && !model.isRefreshing }

    private var helpText: String {
        if model.isRefreshing { return "Refreshing…" }
        if !model.manualRefreshAvailable {
            return "Available again in \(model.manualRefreshCountdown) seconds. "
                + "Refreshing too often makes the provider rate limit, which loses the live reading."
        }
        return "Refresh now"
    }
}

/// The wordmark glyph: an original mark, a pulse trace inside a rounded square.
struct VitalsMark: View {
    var size: CGFloat = 16

    var body: some View {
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
                with: .color(VitalsTheme.brand),
                style: StrokeStyle(lineWidth: max(1.4, canvasSize.height * 0.11), lineJoin: .round)
            )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
