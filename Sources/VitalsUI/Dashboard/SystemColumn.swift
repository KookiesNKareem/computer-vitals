import SwiftUI
import VitalsCore

/// The system column: CPU, memory, battery, network.
///
/// No reading carries a status chip. A healthy value needs no label; only the exceptional
/// reading earns a hue, a shape, and a word. Freshness is stated once in the header rather
/// than stamped on every row.
struct SystemColumn: View {
    let module: Module<SystemMetrics>
    let isCompact: Bool
    let criticalDisk: DiskCapacity?

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        Panel(title: Self.title, accessory: subtitle, spokenLabel: accessibilityHeader) {
            if let metrics = module.value {
                VStack(spacing: VitalsTheme.Spacing.element) {
                    // Disk earns a row on the daily window only when free space is genuinely
                    // low. It is otherwise a weekly concern, shown in full only by the
                    // dormant diagnostics view.
                    if let criticalDisk {
                        DiskAlertRow(disk: criticalDisk)
                    }
                    if isCompact {
                        CompactSystemStrip(metrics: metrics)
                    } else {
                        CPURow(metrics: metrics)
                        MemoryRow(memory: metrics.memory)
                        BatteryRow(battery: metrics.battery)
                        NetworkRow(network: metrics.network)
                    }
                }
            } else {
                // System readings need no credential and no network, so this state lasts only
                // until the first sample lands.
                QuietNote(text: "Reading system metrics…")
            }
        }
        // The rule goes on the panel rather than on the rows: the panel's own padding is
        // what keeps a marker off the readings it is marking.
        .marksReadingNotCurrent(
            marksNotCurrent, cornerRadius: VitalsTheme.Layout.panelCorner
        )
    }

    private static let title = "System"

    private var marksNotCurrent: Bool { module.isShowingStaleValue }

    /// The sentence the panel is announced with, the way `ProviderCard.accessibilityHeader`
    /// is: the badge that carries this on screen is hidden from VoiceOver, so the state has
    /// to reach the reader through the container's own label.
    ///
    /// Internal rather than private so a test can read what VoiceOver is given.
    var accessibilityHeader: String {
        guard marksNotCurrent else { return Self.title }
        return "\(Self.title), \(NotCurrentMark.spoken)"
    }

    /// The panel's title-line accessory: the marking, or the machine.
    ///
    /// One or the other, never both. This column is 40% of the window, so at the narrower
    /// two-column widths a badge and a brand line together have nowhere to go but into each
    /// other. The badge wins while it is there: which Mac this is does not change, and
    /// whether these numbers are current does.
    private var subtitle: AnyView? {
        guard let metrics = module.value else { return nil }
        if marksNotCurrent { return AnyView(NotCurrentBadge()) }
        guard !isCompact else { return nil }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return AnyView(
            Text(
                "\(metrics.topology.brand) · macOS "
                    + "\(version.majorVersion).\(version.minorVersion)"
            )
            .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
            .foregroundStyle(palette.ink4)
        )
    }
}

/// A named reading with a headline value, a rail, and supporting detail.
///
/// Every system row is built from this, which is what keeps their baselines, rail
/// thickness, and detail spacing identical.
private struct SystemRow<Detail: View>: View {
    let label: String
    /// The value, or nil when there is nothing to show yet.
    let value: String?
    let fraction: Double?
    let severity: Severity
    let accessibilityValue: String
    @ViewBuilder var detail: Detail

    @Environment(\.vitalsPalette) private var palette
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.tight) {
                MicroLabel(text: label)
                Spacer(minLength: VitalsTheme.Spacing.tight)
                if let word = severity.word, severity >= .warning {
                    SeverityBadge(severity: severity, text: word)
                }
                Text(value ?? "—")
                    .font(VitalsTheme.number(VitalsTheme.FontSize.metric, weight: .medium))
                    .foregroundStyle(
                        value == nil
                            ? palette.ink3
                            : severity.style(palette: palette, differentiateWithoutColor: differentiateWithoutColor).tint
                    )
                    .monospacedDigit()
            }
            MetricRail(fraction: fraction, severity: severity)
            detail
                .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                .foregroundStyle(palette.ink4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(accessibilityValue)
    }
}

private struct CPURow: View {
    let metrics: SystemMetrics

    var body: some View {
        let load = metrics.cpu
        SystemRow(
            label: "CPU",
            // Utilisation is a delta between two samples, so the first tick has no value.
            // An em dash reads as absence; 0% would read as a measurement.
            value: load.busyPercent.map { "\(Int($0.rounded()))%" },
            fraction: load.busyPercent.map { $0 / 100 },
            severity: Severity.cpuUtilisation(busyPercent: load.busyPercent),
            accessibilityValue: accessibilityValue
        ) {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                Text(metrics.topology.coreSummary)
                // Load average is kernel-maintained rather than a delta, so it is available
                // immediately even while utilisation is not.
                Text(
                    String(
                        format: "load %.2f · %.2f · %.2f",
                        load.loadAverage.one, load.loadAverage.five, load.loadAverage.fifteen
                    )
                )
                .monospacedDigit()
                if load.busyPercent == nil {
                    Text("measuring… utilisation needs two samples")
                }
            }
        }
    }

    /// Load and instantaneous CPU legitimately disagree - load counts waiting work, CPU%
    /// counts running work - so both are spoken.
    private var accessibilityValue: String {
        let load = metrics.cpu
        let utilisation = load.busyPercent.map {
            "\(Int($0.rounded())) percent busy across \(metrics.topology.logicalCores) cores"
        } ?? "still measuring, utilisation needs two samples"
        return utilisation + ", " + String(format: "load average %.2f", load.loadAverage.one)
    }
}

private struct MemoryRow: View {
    let memory: MemoryUsage?

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        if let memory {
            reading(memory)
        } else {
            // Absent, not zero. A failed page-count read has no percentage, and an empty
            // rail beside "0%" would read as a machine using no memory at all.
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
                MicroLabel(text: "Memory")
                QuietNote(text: "No reading for this sample. The next one recovers it.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Memory")
            .accessibilityValue("no reading for this sample")
        }
    }

    private func reading(_ memory: MemoryUsage) -> some View {
        let severity = Severity.memory(pressure: memory.pressure)
        return SystemRow(
            label: "Memory",
            value: "\(Int((memory.usedFraction * 100).rounded()))%",
            fraction: memory.usedFraction,
            // Pressure, not raw used percentage, decides whether this reads as a problem:
            // used% on macOS runs high while the machine is completely healthy.
            severity: severity,
            accessibilityValue: Self.accessibilityValue(memory)
        ) {
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                Text("\(memory.used.formatted()) / \(memory.total.formatted())")
                    .monospacedDigit()
                Text("compressed \(memory.compressed.formatted()) · swap \(memory.swapUsed.formatted())")
                    .monospacedDigit()
                // A word as well as a hue, and only when there is something to say.
                if severity > .calm {
                    Text("pressure \(memory.pressure.label.lowercased())")
                        .foregroundStyle(severity.style(palette: palette).tint)
                }
            }
        }
    }

    private static func accessibilityValue(_ memory: MemoryUsage) -> String {
        "\(Int((memory.usedFraction * 100).rounded())) percent used, "
            + "\(memory.used.formatted()) of \(memory.total.formatted()), "
            + "memory pressure \(memory.pressure.label.lowercased())"
    }
}

private struct BatteryRow: View {
    let battery: BatteryState?

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        if let battery {
            SystemRow(
                label: "Battery",
                value: "\(battery.percent)%",
                fraction: Double(battery.percent) / 100,
                severity: Severity.battery(percent: battery.percent, isCharging: battery.isCharging),
                accessibilityValue: accessibilityValue(battery)
            ) {
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                    Text(stateLine(battery)).monospacedDigit()
                    if let health = healthLine(battery) {
                        Text(health).monospacedDigit()
                    }
                }
            }
        } else {
            // Absent, not zero. A desktop has no battery and must not be shown an empty
            // gauge that reads as a flat one.
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
                MicroLabel(text: "Battery")
                QuietNote(text: "No battery on this Mac.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Battery")
            .accessibilityValue("not present on this Mac")
        }
    }

    private func stateLine(_ battery: BatteryState) -> String {
        var parts: [String] = [battery.isCharging ? "charging" : "on battery"]
        if let seconds = battery.secondsRemaining {
            let text = String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60)
            parts.append(battery.isCharging ? "full in \(text)" : "\(text) remaining")
        } else {
            // macOS reports no estimate while it works one out. It must never read as 0:00.
            parts.append("estimating…")
        }
        return parts.joined(separator: " · ")
    }

    private func healthLine(_ battery: BatteryState) -> String? {
        var parts: [String] = []
        if let cycles = battery.cycleCount { parts.append("\(cycles) cycles") }
        if let health = battery.healthPercent { parts.append("health \(health)%") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func accessibilityValue(_ battery: BatteryState) -> String {
        var parts = ["\(battery.percent) percent", battery.isCharging ? "charging" : "on battery"]
        if let seconds = battery.secondsRemaining {
            parts.append(
                (battery.isCharging ? "full in " : "")
                    + "\(seconds / 3600) hours \((seconds % 3600) / 60) minutes"
                    + (battery.isCharging ? "" : " remaining")
            )
        }
        if let health = battery.healthPercent { parts.append("health \(health) percent") }
        if let word = Severity.battery(percent: battery.percent, isCharging: battery.isCharging).word {
            parts.append(word)
        }
        return parts.joined(separator: ", ")
    }
}

private struct NetworkRow: View {
    let network: NetworkThroughput?

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            MicroLabel(text: network.map { "Network · \($0.interface)" } ?? "Network")
            if let network {
                HStack(alignment: .firstTextBaseline, spacing: VitalsTheme.Spacing.panel) {
                    throughput(network.bytesInPerSecond, direction: "in")
                    throughput(network.bytesOutPerSecond, direction: "out")
                    Spacer(minLength: 0)
                }
                if let gateway = network.gateway {
                    Text("gateway \(gateway)")
                        .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                        .foregroundStyle(palette.ink4)
                        .monospacedDigit()
                }
            } else {
                // Throughput is a delta between two samples, so the first tick genuinely has
                // no rate. 0 MB/s would be a claim; this is an absence.
                QuietNote(text: "Measuring… throughput needs two samples.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network")
        .accessibilityValue(accessibilityValue)
    }

    /// Splits the number from its unit so the monospaced figures stay tabular without the
    /// unit inheriting the wide monospace space.
    private func throughput(_ bytesPerSecond: Double, direction: String) -> some View {
        let parts = Self.rateParts(bytesPerSecond)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            ValueWithUnit(value: parts.value, unit: parts.unit, size: VitalsTheme.FontSize.rowValue)
            Text(direction)
                .font(VitalsTheme.label(10))
                .foregroundStyle(palette.ink4)
        }
    }

    static func rateParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        if bytesPerSecond < 1_024 { return (String(format: "%.0f", bytesPerSecond), "B/s") }
        if bytesPerSecond < 1_048_576 {
            return (String(format: "%.0f", bytesPerSecond / 1_024), "KB/s")
        }
        return (String(format: "%.1f", bytesPerSecond / 1_048_576), "MB/s")
    }

    private var accessibilityValue: String {
        guard let network else { return "still measuring, throughput needs two samples" }
        let inbound = Self.rateParts(network.bytesInPerSecond)
        let outbound = Self.rateParts(network.bytesOutPerSecond)
        return "\(inbound.value) \(inbound.unit) in, \(outbound.value) \(outbound.unit) out, "
            + "interface \(network.interface)"
    }
}

/// The one row disk earns on the daily window, and only below ten percent free.
struct DiskAlertRow: View {
    let disk: DiskCapacity

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        let severity = Severity.disk(disk)
        let style = severity.style(palette: palette)
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
            if let symbol = style.symbolName {
                Image(systemName: symbol)
                    .font(.system(size: VitalsTheme.FontSize.caption, weight: .medium))
                    .foregroundStyle(style.tint)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: VitalsTheme.Spacing.hairline) {
                Text("Disk almost full")
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .medium))
                    .foregroundStyle(style.tint)
                Text("\(disk.available.formatted()) free on \(disk.volumeName)")
                    .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                    .foregroundStyle(palette.ink3)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(VitalsTheme.Spacing.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.wash, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner))
        .overlay(
            RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner)
                .strokeBorder(style.border, lineWidth: palette.hairlineWidth)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk almost full")
        .accessibilityValue("\(disk.available.formatted()) free on \(disk.volumeName), critical")
    }
}

/// The narrow-window form: a three-up strip of just the headline numbers.
struct CompactSystemStrip: View {
    let metrics: SystemMetrics

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: VitalsTheme.Spacing.row) {
            cell(
                "CPU",
                metrics.cpu.busyPercent.map { "\(Int($0.rounded()))%" },
                Severity.cpuUtilisation(busyPercent: metrics.cpu.busyPercent),
                spoken: metrics.cpu.busyPercent.map { "\(Int($0.rounded())) percent busy" }
                    ?? "still measuring"
            )
            cell(
                "Mem",
                metrics.memory.map { "\(Int(($0.usedFraction * 100).rounded()))%" },
                metrics.memory.map { Severity.memory(pressure: $0.pressure) } ?? .calm,
                spoken: metrics.memory.map {
                    "\(Int(($0.usedFraction * 100).rounded())) percent used, "
                        + "pressure \($0.pressure.label.lowercased())"
                } ?? "no reading for this sample"
            )
            if let battery = metrics.battery {
                cell(
                    "Batt",
                    "\(battery.percent)%",
                    Severity.battery(percent: battery.percent, isCharging: battery.isCharging),
                    spoken: "\(battery.percent) percent, \(battery.isCharging ? "charging" : "on battery")"
                )
            }
        }
    }

    private func cell(_ label: String, _ value: String?, _ severity: Severity, spoken: String) -> some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            HStack(spacing: 3) {
                MicroLabel(text: label)
                if severity >= .warning, let symbol = severity.symbolName {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(severity.style(palette: palette).tint)
                        .accessibilityHidden(true)
                }
            }
            Text(value ?? "—")
                .font(VitalsTheme.number(22, weight: .medium))
                .foregroundStyle(value == nil ? palette.ink3 : severity.style(palette: palette).tint)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(VitalsTheme.Spacing.row)
        .background(palette.panelRaised, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.insetCorner))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spoken)
    }
}
