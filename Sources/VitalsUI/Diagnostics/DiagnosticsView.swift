import SwiftUI
import VitalsCore

/// The on-demand diagnostic window.
///
/// A separate window so the glance surface stays uncluttered and this surface can be as
/// dense as it needs to be. It holds the full process list, the machine context, the
/// metrics that left the daily view, and - most importantly - the evidence behind every
/// assessment, including the reasons a large healthy group was *not* flagged.
public struct DiagnosticsView: View {
    @Bindable var model: VitalsViewModel

    public init(model: VitalsViewModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { geometry in
            let isNarrow = geometry.size.width < VitalsTheme.Layout.twoColumnMinimumWidth
            let isCompact = geometry.size.width < VitalsTheme.Layout.compactWidth

            VStack(spacing: 0) {
                header
                Divider().overlay(VitalsTheme.hairline)
                ScrollView {
                    Group {
                        if isNarrow {
                            VStack(spacing: VitalsTheme.Layout.gutter) {
                                suspicionPanel
                                processPanel(isCompact: isCompact)
                                machineContextPanel
                                boundariesPanel
                            }
                        } else {
                            HStack(alignment: .top, spacing: VitalsTheme.Layout.gutter) {
                                VStack(spacing: VitalsTheme.Layout.gutter) {
                                    suspicionPanel
                                    processPanel(isCompact: isCompact)
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                                VStack(spacing: VitalsTheme.Layout.gutter) {
                                    machineContextPanel
                                    boundariesPanel
                                }
                                .frame(maxWidth: 340, alignment: .top)
                            }
                        }
                    }
                    .padding(VitalsTheme.Layout.gutter)
                }
            }
        }
        .background(VitalsTheme.background)
        .frame(
            minWidth: VitalsTheme.Layout.windowMinimumWidth,
            minHeight: VitalsTheme.Layout.windowMinimumHeight
        )
        .onAppear { model.startObserving() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VitalsMark()
            Text("Diagnostics")
                .font(VitalsTheme.text(13, weight: .semibold))
                .foregroundStyle(VitalsTheme.ink)
            Spacer(minLength: 8)
            Toggle("Group helpers", isOn: $model.preferences.rollUpHelpers)
                .toggleStyle(.checkbox)
                .font(VitalsTheme.text(11))
                .foregroundStyle(VitalsTheme.ink3)
                .help("Roll up helper processes so a suite's real total is visible")
            FreshnessReadout(freshness: model.freshness, isCompact: false)
        }
        .padding(.horizontal, VitalsTheme.Layout.gutter)
        .padding(.vertical, 9)
    }

    private func processPanel(isCompact: Bool) -> some View {
        ProcessPanel(
            survey: model.systemMetrics?.processes,
            report: model.suspicionReport,
            headline: nil,  // The full evidence lives in the suspicion panel above.
            sortOrder: $model.preferences.processSortOrder,
            rowLimit: 14,
            isCompact: isCompact,
            coreCount: model.systemMetrics?.topology.logicalCores ?? 0,
            onOpenDiagnostics: nil
        )
    }

    private var suspicionPanel: some View {
        SuspicionPanel(
            report: model.suspicionReport,
            groups: model.systemMetrics?.processes.groups ?? []
        )
    }

    private var machineContextPanel: some View {
        MachineContextPanel(
            metrics: model.systemMetrics,
            report: model.suspicionReport
        )
    }

    private var boundariesPanel: some View {
        BoundariesPanel(survey: model.systemMetrics?.processes)
    }
}

/// The assessment surface: what fired, what did not, and why.
struct SuspicionPanel: View {
    let report: SuspicionReport
    let groups: [ProcessGroup]

    var body: some View {
        Panel(
            title: "Assessment",
            accessory: AnyView(
                Text(report.window.description)
                    .font(VitalsTheme.label(9))
                    .foregroundStyle(VitalsTheme.ink4)
            )
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if labelled.isEmpty {
                    nothingFlagged
                } else {
                    ForEach(labelled, id: \.groupID) { entry in
                        SuspicionBanner(name: entry.name, suspicion: entry.suspicion)
                    }
                }
                // The counterexample. A model that cannot clear a large healthy process has
                // not earned the right to accuse a small unhealthy one, so the clearances are
                // shown with their reasons rather than left implicit.
                ForEach(report.cleared) { cleared in
                    ClearedGroupView(cleared: cleared)
                }
                Text(
                    "Assessments need sustained, correlated evidence over a complete observation "
                        + "window. Size alone is never a signal, and Computer Vitals never stops, "
                        + "slows, or changes any process."
                )
                .font(VitalsTheme.text(10))
                .foregroundStyle(VitalsTheme.ink4)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var labelled: [(groupID: String, name: String, suspicion: Suspicion)] {
        report.verdicts
            .filter { $0.value.hasLabel }
            .map { groupID, suspicion in
                let name = groups.first { $0.groupID == groupID }?.titleWithCount ?? groupID
                return (groupID, name, suspicion)
            }
            // Strong first, then alphabetical so the order is stable between ticks.
            .sorted { ($0.suspicion.isStrong ? 0 : 1, $0.name) < ($1.suspicion.isStrong ? 0 : 1, $1.name) }
    }

    private var nothingFlagged: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(VitalsTheme.ok)
                    .accessibilityHidden(true)
                Text("Nothing flagged")
                    .font(VitalsTheme.text(13, weight: .semibold))
                    .foregroundStyle(VitalsTheme.ok)
            }
            Text(explanation)
                .font(VitalsTheme.text(11))
                .foregroundStyle(VitalsTheme.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var explanation: String {
        if !report.window.isComplete {
            return "Still building a complete observation window. Assessments are suppressed until "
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                MicroLabel(text: "Considered, not flagged")
                Text(cleared.displayName)
                    .font(VitalsTheme.text(12, weight: .semibold))
                    .foregroundStyle(VitalsTheme.ink)
                Spacer(minLength: 4)
                Text(cleared.footprint.formatted())
                    .font(VitalsTheme.number(11))
                    .foregroundStyle(VitalsTheme.ink3)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(cleared.misses) { miss in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(miss.signal.code)
                            .font(VitalsTheme.label(9))
                            .foregroundStyle(VitalsTheme.ink3)
                        Text(miss.detail)
                            .font(VitalsTheme.text(11))
                            .foregroundStyle(VitalsTheme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            VitalsTheme.panelRaised, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 3)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(cleared.displayName) considered and not flagged")
    }
}

/// Machine context, including the readings that left the daily window.
struct MachineContextPanel: View {
    let metrics: SystemMetrics?
    let report: SuspicionReport

    var body: some View {
        Panel(title: "Machine context") {
            if let metrics {
                VStack(alignment: .leading, spacing: 11) {
                    contextRow(
                        "Memory pressure",
                        value: metrics.memory.pressure.label,
                        color: metrics.memory.pressure > .nominal ? VitalsTheme.warn : VitalsTheme.ok,
                        detail: [
                            "\(Int(metrics.memory.availableFraction * 100))% available",
                            "swap \(metrics.memory.swapUsed.formatted()) of \(metrics.memory.swapTotal.formatted())",
                        ]
                    )
                    contextRow(
                        "Machine health",
                        value: report.machineDegraded ? "Degraded" : "Nominal",
                        color: report.machineDegraded ? VitalsTheme.warn : VitalsTheme.ok,
                        detail: healthDetail
                    )
                    if let disk = metrics.disk {
                        // Disk lives here rather than on the daily window: it is a weekly
                        // concern, moving by gigabytes per day rather than per second.
                        contextRow(
                            "Disk · \(disk.volumeName)",
                            value: "\(Int(disk.usedFraction * 100))%",
                            color: disk.isCritical ? VitalsTheme.critical : VitalsTheme.brand,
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

    private func contextRow(_ label: String, value: String, color: Color, detail: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                MicroLabel(text: label)
                Spacer(minLength: 8)
                Text(value)
                    .font(VitalsTheme.number(13, weight: .semibold))
                    .foregroundStyle(color)
            }
            ForEach(detail, id: \.self) { line in
                Text(line)
                    .font(VitalsTheme.text(10))
                    .foregroundStyle(VitalsTheme.ink4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(([value] + detail).joined(separator: ", "))
    }
}

/// What this app deliberately does not read, stated once where it belongs.
///
/// The plan's rule for a metric that needs privilege is that it is simply absent from the
/// daily window and explained once in diagnostics. This is that explanation.
struct BoundariesPanel: View {
    let survey: ProcessSurvey?

    var body: some View {
        Panel(title: "What is not measured") {
            VStack(alignment: .leading, spacing: 9) {
                if let survey, survey.unreadableProcessCount > 0 {
                    Text(
                        "\(survey.readableProcessCount) of \(survey.totalProcessCount) processes are "
                            + "readable. The other \(survey.unreadableProcessCount) belong to other "
                            + "users - system daemons and the window server - and macOS requires "
                            + "elevated privileges to read their CPU and memory."
                    )
                    .font(VitalsTheme.text(11))
                    .foregroundStyle(VitalsTheme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    Text(
                        "Computer Vitals will not install a privileged helper or ask for an admin "
                            + "password, so those processes are absent from the list above rather "
                            + "than estimated. The CPU and memory readings for the machine as a whole "
                            + "need no privilege and do include them, which is why the list does not "
                            + "add up to the totals."
                    )
                    .font(VitalsTheme.text(11))
                    .foregroundStyle(VitalsTheme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Divider().overlay(VitalsTheme.hairline)
                VStack(alignment: .leading, spacing: 5) {
                    boundary("No temperature, fan speed, or thermal reading is collected anywhere.")
                    boundary("No command lines, document names, window titles, or URLs are read.")
                    boundary("Nothing is written to disk, sent anywhere, or kept after quitting.")
                    boundary("No process is ever stopped, slowed, or changed.")
                }
            }
        }
    }

    private func boundary(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("·")
                .font(VitalsTheme.text(11))
                .foregroundStyle(VitalsTheme.ink4)
                .accessibilityHidden(true)
            Text(text)
                .font(VitalsTheme.text(11))
                .foregroundStyle(VitalsTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
