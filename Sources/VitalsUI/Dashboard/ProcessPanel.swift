import SwiftUI
import VitalsCore

/// "What's using this Mac" - the diagnostic surface, not a leaderboard.
///
/// Two sort orders, because CPU and memory are separate questions with separate
/// answers. Helpers rolled up, because a helper suite's real total is invisible per-PID.
/// A readable number beside every bar, because a bar alone cannot be diagnosed. And the
/// units explained in the product rather than only in a document.
struct ProcessPanel: View {
    let survey: ProcessSurvey?
    let report: SuspicionReport
    let headline: (name: String, suspicion: Suspicion)?
    @Binding var sortOrder: ProcessSortOrder
    let rowLimit: Int
    let isCompact: Bool
    let coreCount: Int
    var onOpenDiagnostics: (() -> Void)?

    var body: some View {
        Panel(title: "What's using this Mac", accessory: AnyView(accessory)) {
            if let survey {
                VStack(alignment: .leading, spacing: 10) {
                    // The only thing a verdict changes on the daily window: one banner, with
                    // its reasons and its observation window.
                    if let headline, headline.suspicion.hasLabel {
                        SuspicionBanner(name: headline.name, suspicion: headline.suspicion)
                    }
                    ProcessTable(
                        groups: Array(survey.sorted(by: sortOrder).prefix(rowLimit)),
                        sortOrder: sortOrder,
                        isCompact: isCompact
                    )
                    if headline == nil || !(headline?.suspicion.hasLabel ?? false) {
                        NothingFlaggedNote(report: report, survey: survey)
                    }
                    UnitExplanation(coreCount: coreCount)
                }
            } else {
                QuietNote(text: "Reading processes…")
            }
        }
    }

    private var accessory: some View {
        HStack(spacing: 8) {
            Picker("Sort by", selection: $sortOrder) {
                ForEach(ProcessSortOrder.allCases, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 150)
            .accessibilityLabel("Sort processes by")
            if let onOpenDiagnostics {
                Button("Details", action: onOpenDiagnostics)
                    .buttonStyle(.link)
                    .font(VitalsTheme.text(11))
                    .accessibilityHint("Opens the diagnostics window")
            }
        }
    }
}

/// The process rows.
struct ProcessTable: View {
    let groups: [ProcessGroup]
    let sortOrder: ProcessSortOrder
    let isCompact: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if groups.isEmpty {
                QuietNote(text: "No readable processes yet.")
                    .padding(.top, 6)
            } else {
                ForEach(groups) { group in
                    ProcessRow(group: group, isCompact: isCompact)
                    if group.id != groups.last?.id {
                        Divider().overlay(VitalsTheme.hairline)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            MicroLabel(text: sortOrder.columnHeading)
            Spacer(minLength: 4)
            MicroLabel(text: "CPU").frame(width: isCompact ? 46 : 58, alignment: .trailing)
            MicroLabel(text: "Footprint").frame(width: isCompact ? 62 : 78, alignment: .trailing)
            MicroLabel(text: "").frame(width: 16)
        }
        .padding(.bottom, 5)
        .accessibilityHidden(true)
    }
}

struct ProcessRow: View {
    let group: ProcessGroup
    let isCompact: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.titleWithCount)
                    .font(VitalsTheme.text(12, weight: .medium))
                    .foregroundStyle(VitalsTheme.ink2)
                    // At narrow widths the name wraps rather than truncating: a truncated
                    // process name is the one thing on this row that cannot be guessed.
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if group.suspicion.hasLabel, let label = group.suspicion.label {
                    Text(label)
                        .font(VitalsTheme.label(8))
                        .tracking(0.8)
                        .foregroundStyle(
                            group.suspicion.isStrong ? VitalsTheme.critical : VitalsTheme.warn
                        )
                }
            }
            Spacer(minLength: 4)
            // The readable value, always. A bar with no number is a leaderboard.
            Text(cpuText)
                .font(VitalsTheme.number(12))
                .foregroundStyle(VitalsTheme.ink)
                .monospacedDigit()
                .frame(width: isCompact ? 46 : 58, alignment: .trailing)
            Text(group.footprint.formatted())
                .font(VitalsTheme.number(12))
                .foregroundStyle(VitalsTheme.ink)
                .monospacedDigit()
                .frame(width: isCompact ? 62 : 78, alignment: .trailing)
            GrowthGlyph(growth: group.growth)
                .frame(width: 16)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.titleWithCount)
        .accessibilityValue(accessibilityValue)
    }

    /// Sub-one-percent reads as "<1%" rather than "0%", which would claim the process is
    /// using nothing.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                // A shape as well as a hue, so the level does not depend on colour.
                Image(systemName: suspicion.isStrong ? "exclamationmark.2" : "questionmark.circle")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(accentColor)
                    .accessibilityHidden(true)
                Text(suspicion.label ?? "")
                    .font(VitalsTheme.label(10))
                    .tracking(1)
                    .foregroundStyle(accentColor)
                Text(name)
                    .font(VitalsTheme.text(12, weight: .semibold))
                    .foregroundStyle(VitalsTheme.ink)
                Spacer(minLength: 4)
                if let window = suspicion.window {
                    Text("observed \(Int(window.duration / 60))m")
                        .font(VitalsTheme.label(8))
                        .foregroundStyle(VitalsTheme.ink4)
                }
            }
            // Every firing signal with its measured value. No label ever appears without them.
            VStack(alignment: .leading, spacing: 2) {
                ForEach(suspicion.reasons) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(reason.signal.code)
                            .font(VitalsTheme.label(9))
                            .foregroundStyle(VitalsTheme.brand)
                        Text(reason.detail)
                            .font(VitalsTheme.text(11))
                            .foregroundStyle(VitalsTheme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // Says suspicion, never cause - and says so in the product, not just the docs.
            Text("Correlation over the observation window, not proof. Nothing is stopped or slowed.")
                .font(VitalsTheme.text(10))
                .foregroundStyle(VitalsTheme.ink4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accentColor.opacity(0.10),
            in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 3)
                .strokeBorder(accentColor.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(suspicion.label ?? "Assessment") for \(name)")
    }

    private var accentColor: Color {
        suspicion.isStrong ? VitalsTheme.critical : VitalsTheme.warn
    }
}

/// What the surface says when nothing is flagged - which should be almost always.
struct NothingFlaggedNote: View {
    let report: SuspicionReport
    let survey: ProcessSurvey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("Nothing flagged")
                .font(VitalsTheme.text(11, weight: .medium))
                .foregroundStyle(VitalsTheme.ok)
            Text(subtitle)
                .font(VitalsTheme.text(10))
                .foregroundStyle(VitalsTheme.ink4)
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

/// The unit explanation, stated in the product.
///
/// Both units are routinely misread: memory as disk size or a lifetime total, and CPU as
/// a share of the whole machine.
struct UnitExplanation: View {
    let coreCount: Int

    var body: some View {
        Text(
            "Footprint is live memory in use right now - the same number Activity Monitor shows - "
                + "not disk size and not a lifetime total. CPU is share of one core, so 100% means "
                + "one core fully busy out of \(coreCount). Sorting by CPU and by memory gives "
                + "different answers on purpose."
        )
        .font(VitalsTheme.text(10))
        .foregroundStyle(VitalsTheme.ink4)
        .fixedSize(horizontal: false, vertical: true)
    }
}
