import SwiftUI
import VitalsCore

/// The system column: CPU, memory, battery, network.
///
/// No reading carries a status chip. A healthy value and its hue already say it; only
/// the exceptional reading earns a word, and freshness is stated once in the header
/// rather than stamped on every row.
struct SystemColumn: View {
    let module: Module<SystemMetrics>
    let isCompact: Bool
    let criticalDisk: DiskCapacity?

    var body: some View {
        Panel(
            title: "System",
            accessory: metrics.map { metrics in
                AnyView(
                    Text("\(metrics.topology.brand) · \(subtitleOS)")
                        .font(VitalsTheme.text(10))
                        .foregroundStyle(VitalsTheme.ink4)
                )
            }
        ) {
            if let metrics {
                VStack(spacing: 12) {
                    // Disk earns a row on the daily window only when free space is genuinely
                    // low. It is otherwise a weekly concern and lives in diagnostics.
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
                .staleValue(module.isShowingStaleValue)
            } else {
                // System readings need no credential and no network, so this state is brief -
                // it is the interval before the first sample lands.
                QuietNote(text: "Reading system metrics…")
            }
        }
    }

    private var metrics: SystemMetrics? { module.value }

    private var subtitleOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion)"
    }
}

/// A named reading with a big value, a rail, and supporting detail.
private struct SystemRow<Detail: View>: View {
    let label: String
    let value: String
    let fraction: Double?
    let color: Color
    let accessibilityValue: String
    @ViewBuilder var detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                MicroLabel(text: label)
                Spacer(minLength: 8)
                Text(value)
                    .font(VitalsTheme.number(20, weight: .semibold))
                    .foregroundStyle(color)
                    .monospacedDigit()
            }
            if let fraction {
                MetricRail(fraction: fraction, color: color)
            }
            detail
                .font(VitalsTheme.text(10))
                .foregroundStyle(VitalsTheme.ink4)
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
            // Utilisation is a delta between two samples, so the first tick has no value to
            // show. An em dash reads as absence; "0%" would read as a measurement.
            value: load.busyPercent.map { "\(Int($0.rounded()))%" } ?? "—",
            fraction: load.busyPercent.map { $0 / 100 },
            color: load.busyPercent.map { VitalsTheme.usageColor(fraction: $0 / 100) } ?? VitalsTheme.ink3,
            accessibilityValue: accessibilityValue
        ) {
            VStack(alignment: .leading, spacing: 1) {
                Text(metrics.topology.coreSummary)
                // Load average is a kernel-maintained figure rather than a delta, so it is
                // available immediately even while utilisation is not.
                Text(
                    String(
                        format: "load %.2f · %.2f · %.2f",
                        load.loadAverage.one, load.loadAverage.five, load.loadAverage.fifteen
                    )
                )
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
    let memory: MemoryUsage

    var body: some View {
        SystemRow(
            label: "Memory",
            value: "\(Int((memory.usedFraction * 100).rounded()))%",
            fraction: memory.usedFraction,
            // Pressure, not raw used percentage, decides whether this reads as a problem:
            // used% on macOS runs high while the machine is completely healthy.
            color: pressureColor,
            accessibilityValue: accessibilityValue
        ) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(memory.used.formatted()) / \(memory.total.formatted())")
                Text("compressed \(memory.compressed.formatted()) · swap \(memory.swapUsed.formatted())")
                // A word, not just a hue, and only when there is something to say.
                if memory.pressure > .nominal {
                    Text("pressure \(memory.pressure.label.lowercased())")
                        .foregroundStyle(pressureColor)
                }
            }
        }
    }

    private var pressureColor: Color {
        switch memory.pressure {
        case .nominal: VitalsTheme.brand
        case .warning: VitalsTheme.warn
        case .critical: VitalsTheme.critical
        }
    }

    private var accessibilityValue: String {
        "\(Int((memory.usedFraction * 100).rounded())) percent used, "
            + "\(memory.used.formatted()) of \(memory.total.formatted()), "
            + "memory pressure \(memory.pressure.label.lowercased())"
    }
}

private struct BatteryRow: View {
    let battery: BatteryState?

    var body: some View {
        if let battery {
            SystemRow(
                label: "Battery",
                value: "\(battery.percent)%",
                fraction: Double(battery.percent) / 100,
                color: color(for: battery),
                accessibilityValue: accessibilityValue(battery)
            ) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(stateLine(battery))
                    Text(healthLine(battery))
                }
            }
        } else {
            // Absent, not zero. A desktop has no battery and should not be shown an empty
            // gauge that reads as a flat one.
            VStack(alignment: .leading, spacing: 4) {
                MicroLabel(text: "Battery")
                QuietNote(text: "No battery on this Mac.", color: VitalsTheme.ink4)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Battery")
            .accessibilityValue("not present on this Mac")
        }
    }

    private func color(for battery: BatteryState) -> Color {
        if battery.percent <= 10 && !battery.isCharging { return VitalsTheme.critical }
        if battery.percent <= 20 && !battery.isCharging { return VitalsTheme.warn }
        return VitalsTheme.brand
    }

    private func stateLine(_ battery: BatteryState) -> String {
        var parts: [String] = [battery.isCharging ? "charging" : "on battery"]
        if let seconds = battery.secondsRemaining {
            let text = String(format: "%d:%02d", seconds / 3600, (seconds % 3600) / 60)
            parts.append(battery.isCharging ? "full in \(text)" : "\(text) remaining")
        } else {
            // macOS reports no estimate while it works one out. It must never render as 0:00.
            parts.append("estimating…")
        }
        return parts.joined(separator: " · ")
    }

    private func healthLine(_ battery: BatteryState) -> String {
        var parts: [String] = []
        if let cycles = battery.cycleCount { parts.append("\(cycles) cycles") }
        if let health = battery.healthPercent { parts.append("health \(health)%") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    private func accessibilityValue(_ battery: BatteryState) -> String {
        var parts = ["\(battery.percent) percent", battery.isCharging ? "charging" : "on battery"]
        if let seconds = battery.secondsRemaining {
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            parts.append(
                battery.isCharging
                    ? "full in \(hours) hours \(minutes) minutes"
                    : "\(hours) hours \(minutes) minutes remaining"
            )
        }
        if let health = battery.healthPercent { parts.append("health \(health) percent") }
        return parts.joined(separator: ", ")
    }
}

private struct NetworkRow: View {
    let network: NetworkThroughput?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                MicroLabel(text: network.map { "Network · \($0.interface)" } ?? "Network")
                Spacer(minLength: 8)
            }
            if let network {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    throughput(rate(network.bytesInPerSecond), direction: "in")
                    throughput(rate(network.bytesOutPerSecond), direction: "out")
                    Spacer(minLength: 0)
                }
                if let gateway = network.gateway {
                    Text("gateway \(gateway)")
                        .font(VitalsTheme.text(10))
                        .foregroundStyle(VitalsTheme.ink4)
                }
            } else {
                // Throughput is a delta between two samples, so the first tick after launch
                // genuinely has no rate. 0 MB/s would be a claim; this is an absence.
                QuietNote(text: "Measuring… throughput needs two samples.", color: VitalsTheme.ink4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network")
        .accessibilityValue(accessibilityValue)
    }

    private func throughput(_ value: String, direction: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value)
                .font(VitalsTheme.number(14, weight: .semibold))
                .foregroundStyle(VitalsTheme.ink)
                .monospacedDigit()
            Text(direction)
                .font(VitalsTheme.label(8))
                .foregroundStyle(VitalsTheme.ink4)
        }
    }

    private func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1_024 { return String(format: "%.0f B/s", bytesPerSecond) }
        if bytesPerSecond < 1_048_576 { return String(format: "%.0f KB/s", bytesPerSecond / 1_024) }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
    }

    private var accessibilityValue: String {
        guard let network else { return "still measuring, throughput needs two samples" }
        return "\(rate(network.bytesInPerSecond)) in, \(rate(network.bytesOutPerSecond)) out, "
            + "interface \(network.interface)"
    }
}

/// The one row disk earns on the daily window, and only below ten percent free.
struct DiskAlertRow: View {
    let disk: DiskCapacity

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(VitalsTheme.critical)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Disk almost full")
                    .font(VitalsTheme.text(12, weight: .semibold))
                    .foregroundStyle(VitalsTheme.critical)
                Text("\(disk.available.formatted()) free on \(disk.volumeName)")
                    .font(VitalsTheme.text(10))
                    .foregroundStyle(VitalsTheme.ink3)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(
            VitalsTheme.critical.opacity(0.10),
            in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 3)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk almost full")
        .accessibilityValue("\(disk.available.formatted()) free on \(disk.volumeName)")
    }
}

/// The narrow-window form: a three-up strip of just the headline numbers.
struct CompactSystemStrip: View {
    let metrics: SystemMetrics

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            cell(
                "CPU",
                metrics.cpu.busyPercent.map { "\(Int($0.rounded()))%" } ?? "—",
                metrics.cpu.busyPercent.map { VitalsTheme.usageColor(fraction: $0 / 100) }
                    ?? VitalsTheme.ink3,
                spoken: metrics.cpu.busyPercent.map { "\(Int($0.rounded())) percent busy" }
                    ?? "still measuring"
            )
            cell(
                "Mem",
                "\(Int((metrics.memory.usedFraction * 100).rounded()))%",
                metrics.memory.pressure > .nominal ? VitalsTheme.warn : VitalsTheme.brand,
                spoken: "\(Int((metrics.memory.usedFraction * 100).rounded())) percent used, "
                    + "pressure \(metrics.memory.pressure.label.lowercased())"
            )
            if let battery = metrics.battery {
                cell(
                    "Batt",
                    "\(battery.percent)%",
                    VitalsTheme.brand,
                    spoken: "\(battery.percent) percent, \(battery.isCharging ? "charging" : "on battery")"
                )
            }
        }
    }

    private func cell(_ label: String, _ value: String, _ color: Color, spoken: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MicroLabel(text: label)
            Text(value)
                .font(VitalsTheme.number(18, weight: .semibold))
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(
            VitalsTheme.panelRaised, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner - 3)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spoken)
    }
}
