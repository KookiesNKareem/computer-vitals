import SwiftUI
import VitalsCore

/// The on-demand diagnostic window. **Not part of the shipped app.**
///
/// `VitalsScenes` declares no window for this view, so nothing in the current product can
/// bring it on screen. It is kept whole, and kept compiling, because the surface is a
/// considered design worth returning to; re-adding its `Window` scene is the only change
/// required to ship it again. Treat any behaviour described below as dormant, not current.
///
/// A separate window so the glance surface stays uncluttered and this surface can be as
/// dense as it needs to be. It holds the full process list, the machine context, the
/// metrics that left the daily view, and - most importantly - the evidence behind every
/// assessment, including the reasons a large healthy group was *not* flagged.
public struct DiagnosticsView: View {
    @Bindable var model: VitalsViewModel

    @Environment(\.vitalsPalette) private var palette

    public init(model: VitalsViewModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { geometry in
            let isNarrow = geometry.size.width < VitalsTheme.Layout.twoColumnMinimumWidth
            let isCompact = geometry.size.width < VitalsTheme.Layout.compactWidth

            VStack(spacing: 0) {
                header(isCompact: isCompact)
                Rectangle().fill(palette.hairline).frame(height: palette.hairlineWidth)
                ScrollView {
                    Group {
                        if isNarrow {
                            VStack(spacing: VitalsTheme.Spacing.panel) {
                                suspicionPanel
                                processPanel(isCompact: isCompact)
                                machineContextPanel
                                boundariesPanel
                                Spacer(minLength: 0)
                            }
                        } else {
                            HStack(alignment: .top, spacing: VitalsTheme.Spacing.panel) {
                                // Trailing spacers so unequal column heights leave slack between
                                // panels rather than stretching the rows inside them.
                                VStack(spacing: VitalsTheme.Spacing.panel) {
                                    suspicionPanel
                                    processPanel(isCompact: isCompact)
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                                VStack(spacing: VitalsTheme.Spacing.panel) {
                                    machineContextPanel
                                    boundariesPanel
                                    Spacer(minLength: 0)
                                }
                                .frame(width: 330, alignment: .top)
                            }
                        }
                    }
                    .padding(VitalsTheme.Spacing.panel)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(palette.background)
        .frame(
            minWidth: VitalsTheme.Layout.windowMinimumWidth,
            minHeight: VitalsTheme.Layout.windowMinimumHeight
        )
        .reportsWindowVisibility(id: VitalsWindow.diagnostics.rawValue, to: model)
    }

    private func header(isCompact: Bool) -> some View {
        HStack(spacing: VitalsTheme.Spacing.row) {
            VitalsMark()
            if !isCompact {
                Text("Diagnostics")
                    .font(VitalsTheme.text(13, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .tracking(0.3)
            }
            Spacer(minLength: VitalsTheme.Spacing.row)
            Toggle("Group helpers", isOn: $model.preferences.rollUpHelpers)
                .toggleStyle(.checkbox)
                .font(VitalsTheme.text(11))
                .foregroundStyle(palette.ink3)
                .frame(minHeight: ControlMetrics.minimumHitHeight)
                .help("Roll up helper processes so a suite's real total is visible")
            FreshnessReadout(freshness: model.freshness, isCompact: isCompact)
            RefreshButton(model: model)
        }
        .padding(.horizontal, VitalsTheme.Spacing.panel)
        .padding(.vertical, VitalsTheme.Spacing.row)
        .background(palette.background)
    }

    private func processPanel(isCompact: Bool) -> some View {
        ProcessPanel(
            groups: model.processGroups(limit: 14),
            hasSurvey: model.systemMetrics != nil,
            report: model.suspicionReport,
            // The full evidence lives in the assessment panel above, so the banner is not
            // repeated here.
            headline: nil,
            sortOrder: $model.preferences.processSortOrder,
            isCompact: isCompact,
            coreCount: model.systemMetrics?.topology.logicalCores ?? 0,
            isDetailed: true
        )
    }

    private var suspicionPanel: some View {
        SuspicionPanel(
            report: model.suspicionReport,
            groups: model.systemMetrics?.processes.groups ?? []
        )
    }

    private var machineContextPanel: some View {
        MachineContextPanel(metrics: model.systemMetrics, report: model.suspicionReport)
    }

    private var boundariesPanel: some View {
        BoundariesPanel(survey: model.systemMetrics?.processes)
    }
}

/// The assessment surface: what fired, what did not, and why.
struct SuspicionPanel: View {
    let report: SuspicionReport
    let groups: [ProcessGroup]

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Panel(
            title: "Assessment",
            accessory: AnyView(
                Text(report.window.description)
                    .font(VitalsTheme.label(9))
                    .foregroundStyle(palette.ink4)
                    .monospacedDigit()
            )
        ) {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
                if labelled.isEmpty {
                    nothingFlagged
                } else {
                    ForEach(labelled) { entry in
                        SuspicionBanner(name: entry.displayName, suspicion: entry.suspicion)
                    }
                }
                // The counterexample. A model that cannot clear a large healthy process has not
                // earned the right to accuse a small unhealthy one, so clearances are shown with
                // their reasons rather than left implicit.
                ForEach(report.cleared) { cleared in
                    ClearedGroupView(cleared: cleared)
                }
                Text(
                    "Assessments need sustained, correlated evidence over a complete observation "
                        + "window. Size alone is never a signal, and Computer Vitals never stops, "
                        + "slows, or changes any process."
                )
                .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                .foregroundStyle(palette.ink4)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Strong first, then alphabetical, so the order is stable between ticks - and shared
    /// with the daily window's banner, so the two surfaces cannot rank the same groups
    /// differently.
    private var labelled: [LabelledSuspicion] {
        report.labelled(in: groups)
    }

    private var nothingFlagged: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(spacing: ControlMetrics.iconLabelGap) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.positive)
                    .accessibilityHidden(true)
                Text("Nothing flagged")
                    .font(VitalsTheme.text(13, weight: .semibold))
                    .foregroundStyle(palette.positive)
            }
            Text(explanation)
                .font(VitalsTheme.text(11))
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var explanation: String {
        if !report.window.isComplete {
            return "Still building a complete observation window. Assessments stay suppressed until "
                + "one full window has been observed without a sampling gap - hiding the window "
                + "stops the timers, which legitimately leaves holes."
        }
        if report.machineDegraded {
            return "The machine is currently degraded, but no group met the correlated evidence "
                + "needed to name it. A degraded machine is not itself evidence against any "
                + "particular process."
        }
        return "No group met even one signal in this window, and the machine is not degraded. "
            + "This is the normal state."
    }
}

/// A group that was considered and deliberately cleared.
struct ClearedGroupView: View {
    let cleared: ClearedGroup

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
                MicroLabel(text: "Considered, not flagged")
                Text(cleared.displayName)
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: VitalsTheme.Spacing.tight)
                Text(cleared.footprint.formatted())
                    .font(VitalsTheme.number(11))
                    .foregroundStyle(palette.ink3)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                ForEach(cleared.misses) { miss in
                    SignalLine(code: miss.signal.code, detail: miss.detail, emphasised: false)
                }
            }
        }
        .padding(VitalsTheme.Spacing.row + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panelRaised, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(cleared.displayName) considered and not flagged")
    }
}

/// Machine context, including the readings that left the daily window.
struct MachineContextPanel: View {
    let metrics: SystemMetrics?
    let report: SuspicionReport

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Panel(title: "Machine context") {
            if let metrics {
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
                    if let memory = metrics.memory {
                        contextRow(
                            "Memory pressure",
                            value: memory.pressure.label,
                            severity: Severity.memory(pressure: memory.pressure),
                            detail: [
                                "\(Int(memory.availableFraction * 100))% available",
                                "swap \(memory.swapUsed.formatted()) of \(memory.swapTotal.formatted())",
                            ]
                        )
                    } else {
                        contextRow(
                            "Memory pressure",
                            value: "—",
                            severity: .calm,
                            detail: ["no reading for this sample, so no assessment rests on one"]
                        )
                    }
                    contextRow(
                        "Machine health",
                        value: report.machineDegraded ? "Degraded" : "Nominal",
                        severity: report.machineDegraded ? .warning : .calm,
                        detail: healthDetail
                    )
                    if let disk = metrics.disk {
                        // Disk lives here rather than on the daily window: it is a weekly concern,
                        // moving by gigabytes per day rather than per second.
                        contextRow(
                            "Disk · \(disk.volumeName)",
                            value: "\(Int(disk.usedFraction * 100))% used",
                            severity: Severity.disk(disk),
                            detail: [
                                "\(disk.used.formatted()) of \(disk.total.formatted())",
                                "\(disk.available.formatted()) free",
                            ]
                        )
                    }
                }
            } else {
                QuietNote(text: "Reading machine context…")
            }
        }
    }

    private var healthDetail: [String] {
        var lines: [String] = []
        if let degradedFor = report.machineDegradedFor {
            lines.append("degraded for \(Int(degradedFor))s")
        }
        lines.append(report.window.description)
        return lines
    }

    /// Whether the value a row is about to print already states its severity in words.
    ///
    /// Memory pressure reads "Warning"/"Critical", which is the same vocabulary as
    /// `Severity.word`, so a badge beside it would say the word twice. The rule lives here
    /// rather than at any one call site, so a future row cannot reintroduce the repetition.
    nonisolated static func valueStatesSeverity(_ value: String, severity: Severity) -> Bool {
        guard let word = severity.word else { return false }
        return value.caseInsensitiveCompare(word) == .orderedSame
    }

    private func contextRow(
        _ label: String,
        value: String,
        severity: Severity,
        detail: [String]
    ) -> some View {
        // When the value is itself the severity word, the symbol carries the severity
        // instead of the badge - still never hue alone, but the word is said once.
        let valueSaysIt = Self.valueStatesSeverity(value, severity: severity)
        return VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.tight) {
                MicroLabel(text: label)
                Spacer(minLength: VitalsTheme.Spacing.tight)
                if severity >= .warning {
                    if valueSaysIt {
                        if let symbol = severity.symbolName {
                            Image(systemName: symbol)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(severity.style(palette: palette).tint)
                                .accessibilityHidden(true)
                        }
                    } else if let word = severity.word {
                        SeverityBadge(severity: severity, text: word)
                    }
                }
                Text(value)
                    .font(VitalsTheme.number(VitalsTheme.FontSize.rowValue, weight: .semibold))
                    .foregroundStyle(
                        severity == .calm ? palette.ink : severity.style(palette: palette).tint
                    )
                    .monospacedDigit()
            }
            ForEach(detail, id: \.self) { line in
                Text(line)
                    .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                    .foregroundStyle(palette.ink4)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(
            ([value] + detail + (valueSaysIt ? [] : [severity.word].compactMap { $0 }))
                .joined(separator: ", ")
        )
    }
}

/// What this app deliberately does not read, stated once where it belongs.
///
/// The rule for a metric that needs privilege is that it is simply absent from the daily
/// window and explained once in diagnostics. This is that explanation.
struct BoundariesPanel: View {
    let survey: ProcessSurvey?

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Panel(title: "What is not measured") {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.row) {
                if let survey, survey.unreadableProcessCount > 0 {
                    paragraph(
                        "\(survey.readableProcessCount) of \(survey.totalProcessCount) processes are "
                            + "readable. The other \(survey.unreadableProcessCount) belong to other "
                            + "users - system daemons and the window server - and macOS requires "
                            + "elevated privileges to read their CPU and memory."
                    )
                    paragraph(
                        "Computer Vitals will not install a privileged helper or ask for an admin "
                            + "password, so those processes are absent from the list rather than "
                            + "estimated. The readings for the machine as a whole need no privilege "
                            + "and do include them, which is why the list does not add up to the "
                            + "totals."
                    )
                    Rectangle().fill(palette.hairline).frame(height: palette.hairlineWidth)
                }
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
                    boundary("No temperature, fan speed, or thermal reading is collected anywhere.")
                    boundary("No command lines, document names, window titles, or URLs are read.")
                    boundary("Nothing is written to disk, sent anywhere, or kept after quitting.")
                    boundary("No process is ever stopped, slowed, or changed.")
                }
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(VitalsTheme.text(11))
            .foregroundStyle(palette.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func boundary(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
            Image(systemName: "minus")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(palette.ink4)
                .accessibilityHidden(true)
            Text(text)
                .font(VitalsTheme.text(11))
                .foregroundStyle(palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
