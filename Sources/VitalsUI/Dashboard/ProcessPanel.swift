import SwiftUI
import VitalsCore

/// "What's using this Mac" - a diagnostic surface, not a leaderboard.
///
/// Two sort orders, because CPU and memory are separate questions with separate answers.
/// Helpers rolled up, because a suite's real total is invisible per-PID. A readable number
/// beside every bar, because a bar alone cannot be diagnosed. And the units explained in
/// the product rather than only in a document.
struct ProcessPanel: View {
    /// Already sorted and limited by the view model, which caches the sort per sample. Sorting
    /// here would redo it on every layout pass.
    let groups: [ProcessGroup]
    let hasSurvey: Bool
    let report: SuspicionReport
    let headline: (name: String, suspicion: Suspicion)?
    @Binding var sortOrder: ProcessSortOrder
    let isCompact: Bool
    let coreCount: Int
    /// Diagnostics gets the full unit explanation; the daily window gets the short form.
    var isDetailed: Bool = false
    var onOpenDiagnostics: (() -> Void)?

    var body: some View {
        Panel(title: "What's using this Mac", accessory: AnyView(accessory)) {
            if hasSurvey {
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
                    // The only thing a verdict changes on the daily window: one banner, with its
                    // reasons and its observation window.
                    if let headline, headline.suspicion.hasLabel {
                        SuspicionBanner(name: headline.name, suspicion: headline.suspicion)
                    }
                    ProcessTable(groups: groups, sortOrder: sortOrder, isCompact: isCompact)
                    // Diagnostics has a full Assessment panel above this one, which already says
                    // this at length; repeating it here would be the same message twice on one
                    // screen.
                    if !isDetailed, !(headline?.suspicion.hasLabel ?? false) {
                        NothingFlaggedNote(report: report)
                    }
                    UnitExplanation(coreCount: coreCount, isDetailed: isDetailed)
                }
            } else {
                QuietNote(text: "Reading processes…")
            }
        }
    }

    private var accessory: some View {
        HStack(spacing: VitalsTheme.Spacing.row) {
            VitalsSegmentedPicker(
                label: "Sort processes by",
                selection: $sortOrder,
                title: \.label,
                width: isCompact ? 118 : 140
            )
            if let onOpenDiagnostics {
                Button(action: onOpenDiagnostics) {
                    ControlLabel(
                        title: "Details",
                        systemImage: "list.bullet.rectangle",
                        showsTitle: !isCompact
                    )
                }
                .vitalsButton(.quiet)
                .help("Open the diagnostics window")
            }
        }
    }
}

/// The process rows.
struct ProcessTable: View {
    let groups: [ProcessGroup]
    let sortOrder: ProcessSortOrder
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            header
            if groups.isEmpty {
                QuietNote(text: "No readable processes yet.")
                    .padding(.top, VitalsTheme.Spacing.tight)
            } else {
                ForEach(groups) { group in
                    ProcessRow(group: group, isCompact: isCompact)
                    if group.id != groups.last?.id {
                        Rectangle()
                            .fill(palette.hairline.opacity(0.6))
                            .frame(height: 1)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: VitalsTheme.Spacing.row) {
            MicroLabel(text: sortOrder.columnHeading)
                .lineLimit(1)
            Spacer(minLength: VitalsTheme.Spacing.tight)
            MicroLabel(text: "CPU")
                .lineLimit(1)
                .frame(width: ProcessRow.cpuWidth(isCompact), alignment: .trailing)
            // A column header must never wrap: "FOOTPRIN / T" is worse than a shorter word.
            MicroLabel(text: isCompact ? "Memory" : "Footprint")
                .lineLimit(1)
                .frame(width: ProcessRow.footprintWidth(isCompact), alignment: .trailing)
            Spacer().frame(width: VitalsTheme.Layout.growthColumnWidth)
        }
        .padding(.bottom, VitalsTheme.Spacing.tight)
        .accessibilityHidden(true)
    }
}

struct ProcessRow: View {
    let group: ProcessGroup
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    static func cpuWidth(_ isCompact: Bool) -> CGFloat {
        isCompact ? VitalsTheme.Layout.cpuColumnWidthCompact : VitalsTheme.Layout.cpuColumnWidth
    }

    static func footprintWidth(_ isCompact: Bool) -> CGFloat {
        isCompact
            ? VitalsTheme.Layout.footprintColumnWidthCompact
            : VitalsTheme.Layout.footprintColumnWidth
    }

    var body: some View {
        let severity = Severity.suspicion(group.suspicion)
        HStack(spacing: VitalsTheme.Spacing.row) {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                Text(group.titleWithCount)
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .medium))
                    .foregroundStyle(palette.ink2)
                    // At narrow widths the name wraps rather than truncating: a truncated process
                    // name is the one thing on this row that cannot be inferred.
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if let label = group.suspicion.label {
                    SeverityBadge(severity: severity, text: label)
                }
            }
            Spacer(minLength: VitalsTheme.Spacing.tight)
            // The readable value, always.
            Text(cpuText)
                .font(VitalsTheme.number(VitalsTheme.FontSize.body))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
                .frame(width: Self.cpuWidth(isCompact), alignment: .trailing)
            Text(group.footprint.formatted())
                .font(VitalsTheme.number(VitalsTheme.FontSize.body))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
                .frame(width: Self.footprintWidth(isCompact), alignment: .trailing)
            GrowthGlyph(growth: group.growth)
                .frame(width: VitalsTheme.Layout.growthColumnWidth, alignment: .trailing)
        }
        .padding(.vertical, VitalsTheme.Spacing.tight + 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.titleWithCount)
        .accessibilityValue(accessibilityValue)
    }

    /// Sub-one-percent reads as "<1%" rather than "0%", which would claim the process is
    /// using nothing at all.
    private var cpuText: String {
        if group.cpuPercent >= 1 { return "\(Int(group.cpuPercent.rounded()))%" }
        if group.cpuPercent > 0 { return "<1%" }
        return "0%"
    }

    private var accessibilityValue: String {
        var parts = [
            "\(cpuText) of one core",
            "footprint \(group.footprint.formatted())",
            group.growth.accessibilityDescription,
        ]
        if group.memberCount > 1 { parts.append("\(group.memberCount) processes") }
        if let label = group.suspicion.label { parts.append(label) }
        return parts.joined(separator: ", ")
    }
}

/// The verdict banner. One banner is the whole change a verdict makes to this surface.
struct SuspicionBanner: View {
    let name: String
    let suspicion: Suspicion

    @Environment(\.vitalsPalette) private var palette
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let severity = Severity.suspicion(suspicion)
        let style = severity.style(palette: palette, differentiateWithoutColor: differentiateWithoutColor)
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight + 1) {
            HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
                SeverityBadge(severity: severity, text: suspicion.label ?? "")
                Text(name)
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: VitalsTheme.Spacing.tight)
                if let window = suspicion.window {
                    Text("observed \(Int(window.duration / 60))m")
                        .font(VitalsTheme.label(8))
                        .foregroundStyle(palette.ink4)
                        .monospacedDigit()
                }
            }
            // Every firing signal with its measured value. No label ever appears without them.
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                ForEach(suspicion.reasons) { reason in
                    SignalLine(code: reason.signal.code, detail: reason.detail, emphasised: true)
                }
            }
            // Says suspicion, never cause - and says so in the product, not just the docs.
            Text("Correlation over the observation window, not proof. Nothing is stopped or slowed.")
                .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                .foregroundStyle(palette.ink4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(VitalsTheme.Spacing.row + 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.wash, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner))
        .overlay(
            RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner)
                .strokeBorder(style.border, lineWidth: palette.hairlineWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(suspicion.label ?? "Assessment") for \(name)")
    }
}

/// One signal code and its measured detail. Shared so a firing signal and a cleared one
/// are laid out identically and only their emphasis differs.
struct SignalLine: View {
    let code: String
    let detail: String
    var emphasised: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
            Text(code)
                .font(VitalsTheme.label(9))
                .foregroundStyle(emphasised ? palette.accent : palette.ink3)
                .frame(width: 18, alignment: .leading)
            Text(detail)
                .font(VitalsTheme.text(11))
                .foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the surface says when nothing is flagged, which should be almost always.
struct NothingFlaggedNote: View {
    let report: SuspicionReport

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.positive)
                .accessibilityHidden(true)
            Text("Nothing flagged")
                .font(VitalsTheme.text(11, weight: .medium))
                .foregroundStyle(palette.positive)
            Text(subtitle)
                .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                .foregroundStyle(palette.ink4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// Names the counterexample when there is one: the biggest group on the machine,
    /// explicitly cleared rather than silently ignored.
    private var subtitle: String {
        if !report.window.isComplete {
            return "· still building a full observation window"
        }
        if let largest = report.cleared.first {
            return "· \(largest.displayName) is the largest here and is steady"
        }
        return "· \(report.window.description)"
    }
}

/// The unit explanation, stated in the product rather than only in a document.
///
/// Both units are routinely misread: memory as disk size or a lifetime total, and CPU as a
/// share of the whole machine.
///
/// The daily window gets the short form, so the panel fits at the default window size
/// without the explanation being the thing that scrolls off. Diagnostics - which exists to
/// be dense - gets the full version.
struct UnitExplanation: View {
    let coreCount: Int
    var isDetailed: Bool = false

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Text(isDetailed ? detailed : brief)
            .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
            .foregroundStyle(palette.ink4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var brief: String {
        "Footprint is live memory, as Activity Monitor shows it. CPU is share of one core, so "
            + "100% is one core of \(coreCount)."
    }

    private var detailed: String {
        "Footprint is live memory in use right now - the same number Activity Monitor shows - "
            + "not disk size, not install size, and not a lifetime total. CPU is share of one "
            + "core, so a single group can legitimately read above 100% and the machine's ceiling "
            + "is \(coreCount * 100)%. Sorting by CPU and by memory gives different answers on "
            + "purpose: the largest memory consumer on a Mac often uses no measurable CPU at all."
    }
}
