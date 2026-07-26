import Foundation
import VitalsCore

// vitals-probe: the command-line target from implementation phase P0.
//
// The riskiest work in this product is reading the machine correctly, so it is
// proven here - where a wrong number is visible as text - before any pixel exists.
// It is also the measurement harness: `sample-cost`, `quota-cost`, `watch`, and
// `process-cost` are where the recorded performance figures come from.
//
// Nothing here ships inside the app. It links the same VitalsCore, so what it prints
// is what the app would show.

@main
struct VitalsProbe {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first ?? "all"

        switch command {
        case "all":
            await runAll()
        case "system":
            await printSystem()
        case "processes":
            await printProcesses(sortOrder: arguments.contains("--memory") ? .memory : .cpu)
        case "quota":
            await printQuota()
        case "sample-cost":
            await measureSampleCost(iterations: intOption(arguments, "--iterations") ?? 20)
        case "quota-cost":
            await measureQuotaCost(iterations: intOption(arguments, "--iterations") ?? 3)
        case "watch":
            await watch(
                minutes: doubleOption(arguments, "--minutes") ?? 6,
                interval: doubleOption(arguments, "--interval") ?? 2
            )
        case "process-cost":
            printProcessCost(
                pid: intOption(arguments, "--pid").map(Int32.init),
                seconds: doubleOption(arguments, "--seconds") ?? 2
            )
        case "-h", "--help", "help":
            printUsage()
        default:
            print("unknown command: \(command)\n")
            printUsage()
            exit(2)
        }
    }

    static func printUsage() {
        print(
            """
            vitals-probe - proves the Computer Vitals samplers without any UI

            usage: vitals-probe <command> [options]

              all                            every reading, once (default)
              system                         CPU, memory, battery, network, disk
              processes [--memory]           process groups, CPU or memory order
              quota                          quota windows and reset wording
              sample-cost [--iterations N]   cost of one full native sample
              quota-cost  [--iterations N]   cost of one scoped quota refresh
              watch [--minutes N] [--interval S]
                                             live suspicion observation; reports
                                             every label produced during the run
              process-cost [--pid N] [--seconds S]
                                             footprint and CPU of a running process,
                                             read with this app's own samplers
            """
        )
    }

    // MARK: - Readings

    static func runAll() async {
        await printSystem()
        print("")
        await printProcesses(sortOrder: .cpu)
        print("")
        await printProcesses(sortOrder: .memory)
        print("")
        await printQuota()
    }

    static func printSystem() async {
        let sampler = SystemSampler()
        // Two passes: every rate in this product is a delta between samples, so a
        // single pass legitimately has no CPU or network figure to report.
        _ = await sampler.sample(now: Date())
        try? await Task.sleep(for: .seconds(1))
        let tick = await sampler.sample(now: Date())
        let metrics = tick.metrics

        heading("SYSTEM")
        print("  machine        \(metrics.topology.brand) · \(metrics.topology.coreSummary)")
        if let busy = metrics.cpu.busyPercent {
            print(
                String(
                    format: "  cpu            %.1f%% busy (user %.1f, system %.1f)",
                    busy, metrics.cpu.userPercent ?? 0, metrics.cpu.systemPercent ?? 0
                )
            )
        } else {
            print("  cpu            measuring… (utilisation needs two samples)")
        }
        print(
            String(
                format: "  load           %.2f · %.2f · %.2f",
                metrics.cpu.loadAverage.one, metrics.cpu.loadAverage.five, metrics.cpu.loadAverage.fifteen
            )
        )
        if let memory = metrics.memory {
            print(
                "  memory         \(memory.used.formatted()) of \(memory.total.formatted())"
                    + " (\(Int(memory.usedFraction * 100))%) · pressure \(memory.pressure.label)"
            )
            print(
                "                 app \(memory.appMemory.formatted()) · wired \(memory.wired.formatted())"
                    + " · compressed \(memory.compressed.formatted()) · available \(memory.available.formatted())"
            )
            print("  swap           \(memory.swapUsed.formatted()) of \(memory.swapTotal.formatted())")
            // Recorded explicitly: assuming 4096 here would be a silent 4x error on every
            // memory number above.
            print("  page size      \(memory.pageSize) bytes (read from the host, never assumed)")
        } else {
            print("  memory         no reading (the kernel returned no page counts; never shown as 0)")
        }

        if let battery = metrics.battery {
            var line = "\(battery.percent)% · \(battery.isCharging ? "charging" : "discharging")"
            if let seconds = battery.secondsRemaining {
                line += String(format: " · %d:%02d remaining", seconds / 3600, (seconds % 3600) / 60)
            } else {
                line += " · no estimate yet"
            }
            if let cycles = battery.cycleCount { line += " · \(cycles) cycles" }
            if let health = battery.healthPercent { line += " · health \(health)%" }
            print("  battery        \(line)")
        } else {
            print("  battery        not present on this machine")
        }

        if let network = metrics.network {
            print(
                "  network        \(network.interface) · \(rate(network.bytesInPerSecond)) in"
                    + " · \(rate(network.bytesOutPerSecond)) out · gateway \(network.gateway ?? "unknown")"
            )
        } else {
            print("  network        measuring… (throughput needs two samples)")
        }

        if let disk = metrics.disk {
            print(
                "  disk           \(disk.volumeName) · \(disk.used.formatted()) of \(disk.total.formatted())"
                    + " used (\(Int(disk.usedFraction * 100))%) · \(disk.available.formatted()) free"
                    + (disk.isCritical ? " · CRITICAL" : "")
            )
        }
    }

    static func printProcesses(sortOrder: ProcessSortOrder) async {
        // The probe is the tool for checking a sampler against reality, so it reconnects
        // the dormant enumeration explicitly rather than inheriting the shipped app's
        // `ProcessAnalysis.participatesInSampling` default, which would print an empty
        // table on every machine. See `ProcessAnalysis`.
        let sampler = SystemSampler(samplesProcesses: true)
        _ = await sampler.sample(now: Date())
        try? await Task.sleep(for: .seconds(2))
        let tick = await sampler.sample(now: Date())
        let survey = tick.metrics.processes

        heading("PROCESSES · \(sortOrder.columnHeading.uppercased())")
        print(
            "  \(survey.readableProcessCount) of \(survey.totalProcessCount) processes readable;"
                + " \(survey.unreadableProcessCount) owned by other users and deliberately not read"
        )
        print(pad("GROUP", 38) + pad("CPU", 10, alignRight: true) + pad("FOOTPRINT", 13, alignRight: true) + pad("GROWTH", 8, alignRight: true))
        for group in survey.sorted(by: sortOrder).prefix(12) {
            print(
                pad(group.titleWithCount, 38)
                    + pad(String(format: "%.0f%%", group.cpuPercent), 10, alignRight: true)
                    + pad(group.footprint.formatted(), 13, alignRight: true)
                    + pad(marker(group.growth), 8, alignRight: true)
            )
        }
        print("  CPU is share of ONE core, so a group spread over several cores exceeds 100%.")
        print("  Footprint is live physical memory - the Activity Monitor Memory column.")
    }

    static func printQuota() async {
        let runner = QuotaProcessRunner()
        heading("QUOTA")
        guard runner.isInstalled, let url = runner.executableURL else {
            print("  quota tool not installed - the quota column would show a one-line install hint")
            print("  system health is unaffected")
            return
        }
        print("  tool           \(url.path) (resolved once and pinned)")
        let service = QuotaService(runner: runner)
        let module = await service.refresh(providers: QuotaProvider.v1Providers, trigger: .manual)
        let now = Date()

        switch module.status {
        case .fresh:
            print("  status         fresh")
        case let .stale(reason):
            print("  status         stale (\(reason)) - last good value retained")
        case let .rateLimited(retryAt):
            print("  status         rate limited, retrying at \(retryAt.map(shortTime) ?? "unknown")")
        case .signedOut:
            print("  status         signed out")
        case let .unavailable(reason):
            print("  status         unavailable (\(reason))")
        case .loading:
            print("  status         loading")
        }
        if let detail = module.detail {
            print("  detail         \(detail)  [diagnostics only, never the dashboard]")
        }
        guard let snapshot = module.value else { return }
        print("  schema         version \(snapshot.schemaVersion)")

        for provider in snapshot.providers {
            print("")
            print(
                "  \(provider.label)  plan \(provider.plan ?? "-")"
                    + "  source \(provider.source ?? "-")  status \(provider.status)"
            )
            for window in provider.windows {
                let reset = ResetWording.text(resetsAt: window.resetsAt, now: now) ?? "no reset time reported"
                print("    " + pad(window.label, 30) + pad("\(window.percentRemaining)% left", 12) + reset)
            }
            if let credits = provider.credits {
                let value = credits.isUnlimited ? "unlimited" : String(format: "%.0f", credits.remaining)
                print("    " + pad("Credits", 30) + "\(value) \(credits.unit)")
            }
        }
        print("")
        print("  providers queried  \(QuotaProvider.v1Providers.map(\.rawValue).joined(separator: ","))")
        print(
            "  never queried      \(QuotaProvider.futureProviders.map(\.rawValue).joined(separator: ","))"
                + "  [disabled, so absent from the argument list entirely]"
        )
    }

    // MARK: - Measurement

    static func measureSampleCost(iterations: Int) async {
        // Deliberately the shipped default, unlike `processes` and `watch`: this figure is
        // what the app actually pays per tick, so reconnecting the dormant enumeration here
        // would overstate it.
        let sampler = SystemSampler()
        // Warm up so the figure is steady-state cost rather than first-touch cost.
        _ = await sampler.sample(now: Date())
        var timings: [Double] = []
        var processCount = 0
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            let tick = await sampler.sample(now: Date())
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            processCount = tick.metrics.processes.totalProcessCount
        }
        let sorted = timings.sorted()
        let mean = timings.reduce(0, +) / Double(timings.count)
        heading("SAMPLE COST")
        print("  iterations     \(iterations)")
        print("  processes      \(processCount)")
        print(String(format: "  min            %.3f ms", sorted.first ?? 0))
        print(String(format: "  median         %.3f ms", sorted[sorted.count / 2]))
        print(String(format: "  max            %.3f ms", sorted.last ?? 0))
        print(String(format: "  mean           %.3f ms", mean))
        print(String(format: "  duty cycle     %.4f%% of a 2 s sampling interval", mean / 2000 * 100))
    }

    static func measureQuotaCost(iterations: Int) async {
        let runner = QuotaProcessRunner()
        guard runner.isInstalled else {
            print("quota tool not installed; nothing to measure")
            return
        }
        heading("QUOTA REFRESH COST")
        print("  note: the tool rate-limits under repeated calls, so iterations are spaced")
        var timings: [Double] = []
        for index in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            let outcome = await runner.run(providers: QuotaProvider.v1Providers)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            timings.append(elapsed)
            let label: String
            switch outcome {
            case .success: label = "success"
            case let .failed(exitCode, _, _): label = "failed, exit \(exitCode)"
            case .timedOut: label = "timed out"
            case .notInstalled: label = "not installed"
            }
            print(String(format: "  run %d          %.0f ms (%@)", index + 1, elapsed, label))
            if index < iterations - 1 { try? await Task.sleep(for: .seconds(31)) }
        }
        print(String(format: "  mean           %.0f ms", timings.reduce(0, +) / Double(timings.count)))
    }

    /// Live observation of the suspicion engine.
    ///
    /// This is the ordinary-use acceptance check: it reports every label produced
    /// during a real run, so "zero false strong-suspicion labels on a healthy machine"
    /// is a measurement rather than a claim.
    static func watch(minutes: Double, interval: Double) async {
        // Explicitly reconnected, like `processes`: with the shipped default this would
        // feed empty group sets to the evaluator and report zero labels no matter what
        // the machine was doing - a measurement of nothing.
        let sampler = SystemSampler(samplesProcesses: true)
        var history = ProcessHistoryStore()
        let evaluator = SuspicionEvaluator()
        let deadline = Date().addingTimeInterval(minutes * 60)

        heading("WATCH")
        print(String(format: "  observing for %.0f minutes at %.0f s intervals", minutes, interval))
        print(
            "  window \(Int(SuspicionThresholds.standard.windowDuration))s"
                + " · \(SuspicionThresholds.standard.expectedSampleCount) samples expected"
        )

        var ticks = 0
        var strongLabels = 0
        var worthCheckingLabels = 0
        var sawCompleteWindow = false

        while Date() < deadline {
            let tick = await sampler.sample(now: Date())
            let metrics = tick.metrics
            if let memory = metrics.memory {
                history.record(
                    groups: metrics.processes.groups,
                    machine: MachineConditionSample(
                        cpuBusyPercent: metrics.cpu.busyPercent ?? 0,
                        pressure: memory.pressure,
                        swapUsed: memory.swapUsed
                    ),
                    uptime: tick.uptime
                )
            } else {
                history.recordUnreadableMachine(uptime: tick.uptime)
            }
            let report = evaluator.evaluate(
                groups: metrics.processes.groups, history: history, uptime: tick.uptime
            )
            ticks += 1

            if report.window.isComplete, !sawCompleteWindow {
                sawCompleteWindow = true
                print("  [\(shortTime(Date()))] first complete window; assessments now active")
            }

            for (groupID, verdict) in report.verdicts {
                let name = metrics.processes.groups.first { $0.groupID == groupID }?.titleWithCount ?? groupID
                switch verdict {
                case .strong:
                    strongLabels += 1
                    print("  [\(shortTime(Date()))] STRONG SUSPICION  \(name)")
                    for reason in verdict.reasons { print("      \(reason.signal.code) \(reason.detail)") }
                case .worthChecking:
                    worthCheckingLabels += 1
                    print("  [\(shortTime(Date()))] worth checking    \(name)")
                    for reason in verdict.reasons { print("      \(reason.signal.code) \(reason.detail)") }
                case .none, .suppressed:
                    break
                }
            }
            try? await Task.sleep(for: .seconds(interval))
        }

        print("")
        print("  ticks                       \(ticks)")
        print("  complete window reached     \(sawCompleteWindow ? "yes" : "no")")
        print("  strong-suspicion labels     \(strongLabels)")
        print("  worth-checking labels       \(worthCheckingLabels)")
        print("  groups tracked at end       \(history.trackedGroupCount)")
        print(
            strongLabels == 0
                ? "  RESULT: zero strong-suspicion labels during this run"
                : "  RESULT: \(strongLabels) strong-suspicion label(s) - inspect the evidence above"
        )
    }

    /// Reads a live process with the app's own samplers, which is how the recorded idle
    /// footprint and idle CPU figures are taken - no `ps`, no `top`.
    static func printProcessCost(pid: Int32?, seconds: Double) {
        let target = pid ?? ProcessInfo.processInfo.processIdentifier
        let sampler = ProcessSampler()
        let first = sampler.read()
        // A CPU average over a couple of seconds is dominated by whatever happened to land in
        // that window. The idle budget is stated per minute, so the interval is configurable
        // and the measurement says which one it used.
        Thread.sleep(forTimeInterval: seconds)
        let second = sampler.read()

        guard let before = first.samples.first(where: { $0.key.pid == target }),
              let after = second.samples.first(where: { $0.key.pid == target })
        else {
            print("pid \(target) not found, or not readable by this user")
            exit(1)
        }
        let elapsed = second.uptime - first.uptime
        let cpu = (after.cpuSeconds - before.cpuSeconds) / elapsed * 100
        heading("PROCESS COST")
        print("  pid            \(target) (\(after.executableName))")
        print("  footprint      \(after.footprint.formatted())")
        print(String(format: "  cpu            %.2f%% of one core over %.1f s", cpu, elapsed))
    }

    // MARK: - Formatting

    static func heading(_ title: String) {
        print(title)
        print(String(repeating: "-", count: max(title.count, 20)))
    }

    /// Column padding that counts characters, so a non-ASCII process name does not
    /// shear the table the way a byte-based width would.
    static func pad(_ value: String, _ width: Int, alignRight: Bool = false) -> String {
        let text = value.count > width - 1 ? String(value.prefix(width - 2)) + "…" : value
        let filler = String(repeating: " ", count: max(1, width - text.count))
        return alignRight ? filler + text : text + filler
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1024 { return String(format: "%.0f B/s", bytesPerSecond) }
        if bytesPerSecond < 1_048_576 { return String(format: "%.0f KB/s", bytesPerSecond / 1024) }
        return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
    }

    static func marker(_ growth: GrowthMarker) -> String {
        switch growth {
        case .growing: "up"
        case .shrinking: "down"
        case .steady: "flat"
        }
    }

    static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    static func intOption(_ arguments: [String], _ name: String) -> Int? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return Int(arguments[index + 1])
    }

    static func doubleOption(_ arguments: [String], _ name: String) -> Double? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
        return Double(arguments[index + 1])
    }
}
