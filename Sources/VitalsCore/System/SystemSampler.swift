import Foundation

/// Reads the whole machine, holding the one-sample-ago state that CPU, network,
/// and growth deltas need.
///
/// An actor because it is mutable state read from a background context on a timer:
/// sampling is concurrency-safe by construction, and publication to the UI happens
/// on the main actor at the boundary.
public actor SystemSampler {
    private let cpuSampler = CPUSampler()
    private let memorySampler = MemorySampler()
    private let processSampler = ProcessSampler()
    private let batterySampler = BatterySampler()
    private let networkSampler = NetworkSampler()
    private let diskSampler = DiskSampler()

    /// Read once at launch, never per tick.
    private let topology: CPUTopology
    private let pageSize: Int
    private let totalMemory: ByteCount

    // Previous-sample state.
    private var previousTicks: CPUTicks?
    /// Seconds since boot when `previousTicks` was read, so the gap it spans is measured
    /// rather than assumed to be one cadence interval.
    private var previousTicksUptime: Double?
    private var processBaseline: ProcessGrouper.Baseline?
    private var previousNetworkCounters: InterfaceCounters?
    private var previousNetworkInterface: String?

    // Slow-moving values, refreshed on their own cadences rather than every tick.
    private var cachedBattery: BatteryState?
    private var batterySampledAt: Date?
    private var cachedDisk: DiskCapacity?
    private var diskSampledAt: Date?

    private var grouper: ProcessGrouper

    /// Whether each pass enumerates and groups processes. See `ProcessAnalysis`.
    private let samplesProcesses: Bool

    public init(
        rollUpHelpers: Bool = true,
        samplesProcesses: Bool = ProcessAnalysis.participatesInSampling
    ) {
        topology = cpuSampler.readTopology()
        pageSize = memorySampler.readPageSize()
        totalMemory = memorySampler.readTotalMemory()
        self.samplesProcesses = samplesProcesses
        grouper = ProcessGrouper(
            rollUpHelpers: rollUpHelpers,
            perProcessCPUCeiling: topology.perProcessCeiling
        )
    }

    public var cpuTopology: CPUTopology { topology }

    /// Rebuilding the grouper changes group identity, so the process baseline is
    /// dropped: a delta across two different grouping schemes would be nonsense.
    public func setRollUpHelpers(_ enabled: Bool) {
        guard grouper.rollUpHelpers != enabled else { return }
        grouper.rollUpHelpers = enabled
        processBaseline = nil
    }

    /// How long a baseline may be carried and still describe the machine as it is now.
    ///
    /// A rate across a gap of *unknown* length is not a rate, which is why the gap is
    /// measured rather than assumed. Length alone is not the problem: a CPU percentage is
    /// a ratio of tick deltas, and a throughput divides bytes by the interval they were
    /// counted over, so both stay arithmetically correct over any window. What a very long
    /// window stops being is a description of *now*, so the carry is bounded and anything
    /// past it goes back to being an absence rather than a stale claim.
    static let maximumCarriedGap: Double = 60

    /// Whether two readings are far enough apart to divide, and close enough together to
    /// still be about the present.
    static func spansAMeasurableGap(from previous: Double, to current: Double) -> Bool {
        let gap = current - previous
        return gap > 0 && gap <= maximumCarriedGap
    }

    /// Drops the cross-tick state a pause genuinely invalidates.
    ///
    /// Called when the window becomes visible again. Group identity and the per-process
    /// deltas behind the suspicion window cannot survive a gap - the set of processes
    /// changes underneath them - so the process baseline goes and the window is rebuilt.
    ///
    /// The machine-wide CPU and network baselines are deliberately *kept*. Their gap is
    /// measured rather than unknown (`spansAMeasurableGap`), and discarding them is what
    /// left a reader who glances at the window for less than one cadence interval looking
    /// at "measuring…" forever: the first pass after a resume is immediate and the second
    /// is a full interval later, so a short look only ever produced one sample, and one
    /// sample can carry no rate at all.
    public func invalidateProcessDeltas() {
        processBaseline = nil
    }

    public struct Tick: Sendable {
        public let metrics: SystemMetrics
        /// Seconds since boot, the monotonic timestamp the suspicion engine uses.
        public let uptime: Double
    }

    /// One complete pass over the machine.
    public func sample(now: Date, batteryInterval: TimeInterval = 30, diskInterval: TimeInterval = 300) -> Tick {
        // CPU: cumulative counters, so the percentage is a delta. Read first, so the
        // counters sit as close as possible to the rest of the pass; turned into a
        // percentage below, once the monotonic clock has said how wide the gap was.
        let ticks = cpuSampler.readTicks()

        // Enumerating every process is the most expensive part of a pass. While the
        // surfaces that read groups are dormant it is skipped outright, and uptime -
        // which every delta in this pass is measured against - comes from the same
        // monotonic clock directly instead.
        let survey: ProcessSurvey
        let uptime: Double
        if samplesProcesses {
            let reading = processSampler.read()
            survey = grouper.survey(current: reading, baseline: processBaseline)
            processBaseline = ProcessGrouper.Baseline(reading: reading, grouper: grouper)
            uptime = reading.uptime
        } else {
            survey = .empty
            uptime = processSampler.currentUptime()
        }

        // Absent on the very first pass, and absent again whenever the gap since the last
        // one is too wide to describe the present. Never zero: 0% is a claim.
        var busy: Double?
        var user: Double?
        var system: Double?
        if let ticks, let previousTicks, let previousTicksUptime,
           Self.spansAMeasurableGap(from: previousTicksUptime, to: uptime),
           let percentages = CPUSampler.percentages(previous: previousTicks, current: ticks) {
            busy = percentages.busy
            user = percentages.user
            system = percentages.system
        }
        if let ticks {
            previousTicks = ticks
            previousTicksUptime = uptime
        }

        let loadAverage = cpuSampler.readLoadAverage() ?? (0, 0, 0)
        let cpu = CPULoad(busyPercent: busy, userPercent: user, systemPercent: system, loadAverage: loadAverage)

        // A failed page-count read has no reading, and a fabricated all-zero one would be
        // published as "0% used" under a fresh status. Absence travels instead.
        let memory = memorySampler.readPageCounts().map { pageCounts in
            memorySampler.usage(
                pageCounts: pageCounts,
                pageSize: pageSize,
                total: totalMemory,
                swap: memorySampler.readSwap(),
                pressure: memorySampler.readPressure()
            )
        }

        // Battery is physically slow-moving: cheap to read, but nothing is gained
        // from reading it every two seconds.
        if batterySampledAt == nil || now.timeIntervalSince(batterySampledAt!) >= batteryInterval {
            cachedBattery = batterySampler.read()
            batterySampledAt = now
        }

        if diskSampledAt == nil || now.timeIntervalSince(diskSampledAt!) >= diskInterval {
            cachedDisk = diskSampler.read()
            diskSampledAt = now
        }

        let network = sampleNetwork(uptime: uptime)

        return Tick(
            metrics: SystemMetrics(
                topology: topology,
                cpu: cpu,
                memory: memory,
                battery: cachedBattery,
                network: network,
                disk: cachedDisk,
                processes: survey
            ),
            uptime: uptime
        )
    }

    /// Forces the next pass to re-read the slow-moving values, which is what a
    /// manual refresh should do.
    public func invalidateSlowValues() {
        batterySampledAt = nil
        diskSampledAt = nil
    }

    private func sampleNetwork(uptime: Double) -> NetworkThroughput? {
        guard let primary = networkSampler.primaryInterface() else {
            previousNetworkCounters = nil
            previousNetworkInterface = nil
            return nil
        }
        // Switching networks resets the counters, so the old baseline would produce a
        // wild delta. Start again on the new interface.
        if previousNetworkInterface != primary.name {
            previousNetworkCounters = nil
            previousNetworkInterface = primary.name
        }
        guard let counters = networkSampler.readCounters(interface: primary.name, uptime: uptime) else {
            return nil
        }
        // The same bounded carry the CPU delta uses. A baseline from before a pause is
        // still a baseline as long as the interval it spans is measured and narrow enough
        // to be about now; past that it is dropped rather than divided.
        if let previous = previousNetworkCounters,
           !Self.spansAMeasurableGap(from: previous.uptime, to: counters.uptime) {
            previousNetworkCounters = nil
        }
        let throughput = networkSampler.throughput(
            interface: primary.name,
            gateway: primary.gateway,
            previous: previousNetworkCounters,
            current: counters
        )
        previousNetworkCounters = counters
        return throughput
    }
}
