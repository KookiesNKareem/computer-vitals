import Foundation

/// Decides whether the measured history supports naming a process group.
///
/// The model is deliberately conservative. It needs sustained evidence, it needs
/// correlation with the machine actually getting worse, and it treats size alone as
/// meaningless. On a healthy machine a strong label should essentially never appear.
///
/// What it will not do, by construction:
///
/// - **Claim certainty.** It says "strong suspicion", never "cause". Every label carries its
///   firing signals with measured values and its observation window, so the user can
///   disagree with it.
/// - **Suspect something for being big.** Footprint size is not an input to any signal. A
///   virtual machine holding six gigabytes steadily and a browser helper group holding four
///   and a half steadily are both doing their jobs.
/// - **Act.** Nothing here kills, suspends, renices, quits, or throttles anything.
///
/// ## Cost
///
/// This runs on every tick against every group, and a busy Mac has several hundred groups
/// each holding a 150-sample window. Two things keep that cheap: each group's window is
/// fetched once per pass as a slice and threaded through, and the human-readable explanation
/// for a signal that did *not* fire is only built for the handful of groups whose reasons are
/// actually displayed. Formatting ~1,200 throwaway strings per tick was measurable idle CPU.
public struct SuspicionEvaluator: Sendable {
    public let thresholds: SuspicionThresholds

    public init(thresholds: SuspicionThresholds = .standard) {
        self.thresholds = thresholds
    }

    /// How many cleared groups get their full "considered, not flagged" reasoning.
    static let clearedGroupsShown = 3

    /// Evaluates every group against the recorded history.
    ///
    /// - Parameter uptime: seconds since boot for the current pass.
    public func evaluate(
        groups: [ProcessGroup],
        history: ProcessHistoryStore,
        uptime: Double
    ) -> SuspicionReport {
        // One walk of each group's series for the whole pass.
        var windows: [String: ArraySlice<GroupHistorySample>] = [:]
        windows.reserveCapacity(groups.count)
        for group in groups {
            windows[group.groupID] = history.windowSlice(for: group.groupID, now: uptime)
        }

        // Ranking inputs are computed once across all groups, because S4 is about two
        // independent rankings agreeing.
        let context = RankingContext(
            groups: groups, windows: windows, history: history, thresholds: thresholds
        )

        var verdicts: [String: Suspicion] = [:]
        var clearedCandidates: [(group: ProcessGroup, samples: ArraySlice<GroupHistorySample>)] = []
        var widestWindow = ObservationWindow(
            duration: 0, sampleCount: 0, expectedSampleCount: thresholds.expectedSampleCount, isComplete: false
        )

        for group in groups {
            let samples = windows[group.groupID] ?? []
            let window = history.windowState(samples: samples, now: uptime)
            if window.duration > widestWindow.duration { widestWindow = window }

            // No assessment is offered on a window that cannot be judged. This is what makes
            // hiding the window suppress labels rather than loosen them.
            guard window.isComplete else {
                let isYoung = samples.count > 1
                    && (samples.last!.uptime - samples.first!.uptime)
                        < thresholds.windowDuration - thresholds.sampleInterval
                verdicts[group.groupID] = .suppressed(
                    isYoung
                        ? .tooYoung(observed: window.duration, required: thresholds.windowDuration)
                        : .incompleteWindow
                )
                continue
            }

            // Miss explanations are not built here: on a healthy machine every group takes this
            // path, and only a few of them are ever shown.
            let evaluation = evaluateSignals(
                group: group, samples: samples, context: context, includeMissDetails: false
            )
            let machineDegraded = samples.last?.machine.isDegraded(thresholds: thresholds) ?? false
                || context.machineSwapGrowingNow

            let suspicion: Suspicion
            if evaluation.hits.count >= 2 && machineDegraded {
                // Two independent signals, sustained across the full window, while the machine is
                // measurably worse. This is the only path to a strong label.
                suspicion = .strong(reasons: evaluation.hits, window: window)
            } else if !evaluation.hits.isEmpty {
                // Exactly one signal, or two while machine health is still nominal. An invitation
                // to look, not a verdict.
                suspicion = .worthChecking(reasons: evaluation.hits, window: window)
            } else {
                suspicion = .none
            }
            verdicts[group.groupID] = suspicion

            if case .none = suspicion {
                clearedCandidates.append((group, samples))
            }
        }

        // Show the largest cleared groups first. Clearing the biggest process on the machine
        // explicitly is the point: a model that cannot clear a large healthy process has not
        // earned the right to accuse a small unhealthy one.
        clearedCandidates.sort { $0.group.footprint > $1.group.footprint }
        let cleared = clearedCandidates.prefix(Self.clearedGroupsShown).map { candidate in
            // Second pass, with explanations, for the few that are actually displayed.
            let evaluation = evaluateSignals(
                group: candidate.group,
                samples: candidate.samples,
                context: context,
                includeMissDetails: true
            )
            return ClearedGroup(
                groupID: candidate.group.groupID,
                displayName: candidate.group.titleWithCount,
                footprint: candidate.group.footprint,
                misses: evaluation.misses
            )
        }

        return SuspicionReport(
            verdicts: verdicts.filter { $0.value != .none },
            cleared: Array(cleared),
            window: widestWindow,
            machineDegraded: context.machineDegradedNow,
            machineDegradedFor: context.machineDegradedFor
        )
    }

    // MARK: - Signals

    struct Evaluation {
        var hits: [SignalHit] = []
        var misses: [SignalMiss] = []
    }

    func evaluateSignals(
        group: ProcessGroup,
        samples: ArraySlice<GroupHistorySample>,
        context: RankingContext,
        includeMissDetails: Bool
    ) -> Evaluation {
        var evaluation = Evaluation()
        for signal in SuspicionSignal.allCases {
            let outcome: SignalOutcome
            switch signal {
            case .sustainedCPU:
                outcome = sustainedCPU(samples: samples, includeMissDetails: includeMissDetails)
            case .growthUnderPressure:
                outcome = growthUnderPressure(samples: samples, includeMissDetails: includeMissDetails)
            case .onsetCorrelation:
                outcome = onsetCorrelation(samples: samples, includeMissDetails: includeMissDetails)
            case .multipleSymptoms:
                outcome = multipleSymptoms(
                    group: group, context: context, includeMissDetails: includeMissDetails
                )
            }
            switch outcome {
            case let .fired(hit): evaluation.hits.append(hit)
            case let .didNotFire(miss): if includeMissDetails { evaluation.misses.append(miss) }
            }
        }
        return evaluation
    }

    /// A miss with no explanation, for the passes where nothing will be displayed.
    private func silentMiss(_ signal: SuspicionSignal) -> SignalOutcome {
        .didNotFire(SignalMiss(signal: signal, detail: ""))
    }

    /// S1 - the group held real CPU for most of the window.
    ///
    /// A single spike, a compile that finishes, or a burst during app launch cannot reach 80%
    /// of the window's samples.
    func sustainedCPU(
        samples: ArraySlice<GroupHistorySample>,
        includeMissDetails: Bool = true
    ) -> SignalOutcome {
        guard !samples.isEmpty else {
            guard includeMissDetails else { return silentMiss(.sustainedCPU) }
            return .didNotFire(SignalMiss(signal: .sustainedCPU, detail: "no samples in this window"))
        }
        var busy = 0
        var peak = 0.0
        var total = 0.0
        for sample in samples {
            if sample.cpuPercent >= thresholds.sustainedCPUPercent { busy += 1 }
            peak = max(peak, sample.cpuPercent)
            total += sample.cpuPercent
        }
        let coverage = Double(busy) / Double(samples.count)
        let bar = Int(thresholds.sustainedCPUPercent)

        if coverage >= thresholds.sustainedCPUCoverage {
            return .fired(
                SignalHit(
                    signal: .sustainedCPU,
                    detail: "CPU at or above \(bar)% of a core in \(busy) of \(samples.count) samples, peak \(Int(peak))%"
                )
            )
        }
        guard includeMissDetails else { return silentMiss(.sustainedCPU) }
        if busy == 0 {
            let average = total / Double(samples.count)
            return .didNotFire(
                SignalMiss(
                    signal: .sustainedCPU,
                    detail: "CPU averaged \(Int(average))% of a core, never reaching the \(bar)% bar"
                )
            )
        }
        return .didNotFire(
            SignalMiss(
                signal: .sustainedCPU,
                detail: "CPU reached \(bar)% of a core in only \(busy) of \(samples.count) samples, "
                    + "short of the \(Int(thresholds.sustainedCPUCoverage * 100))% needed"
            )
        )
    }

    /// S2 - the group grew materially *while* the machine's memory situation worsened.
    ///
    /// Growth alone does not fire. A cache filling up on a machine with headroom is normal
    /// behaviour, not a symptom.
    func growthUnderPressure(
        samples: ArraySlice<GroupHistorySample>,
        includeMissDetails: Bool = true
    ) -> SignalOutcome {
        guard let first = samples.first, let last = samples.last, samples.count > 1 else {
            guard includeMissDetails else { return silentMiss(.growthUnderPressure) }
            return .didNotFire(
                SignalMiss(signal: .growthUnderPressure, detail: "not enough samples to measure growth")
            )
        }
        let growth = last.footprint - first.footprint
        let fraction = first.footprint.bytes > 0 ? Double(growth.bytes) / Double(first.footprint.bytes) : 0
        let grewEnough = fraction >= thresholds.growthFractionThreshold
            && growth >= thresholds.growthAbsoluteThreshold

        let pressureWorsened = last.machine.pressure > first.machine.pressure
        let swapGrowth = last.machine.swapUsed - first.machine.swapUsed
        let swapGrewEnough = swapGrowth >= thresholds.swapGrowthThreshold
        let machineWorsened = pressureWorsened || swapGrewEnough

        if grewEnough && machineWorsened {
            var conditions: [String] = []
            if pressureWorsened {
                conditions.append(
                    "pressure moved from \(first.machine.pressure.label.lowercased()) "
                        + "to \(last.machine.pressure.label.lowercased())"
                )
            }
            if swapGrewEnough {
                conditions.append("swap grew \(swapGrowth.formattedSigned())")
            }
            return .fired(
                SignalHit(
                    signal: .growthUnderPressure,
                    detail: "footprint \(first.footprint.formatted()) → \(last.footprint.formatted()) "
                        + "as \(conditions.joined(separator: " and "))"
                )
            )
        }
        guard includeMissDetails else { return silentMiss(.growthUnderPressure) }
        if !grewEnough {
            // The explicit "big but steady" clearance. Size is stated, and stated as a reason the
            // signal did *not* fire.
            let movement = abs(fraction) < 0.02
                ? "held flat at \(last.footprint.formatted())"
                : "moved \(growth.formattedSigned()) from \(first.footprint.formatted())"
            return .didNotFire(SignalMiss(signal: .growthUnderPressure, detail: "footprint \(movement)"))
        }
        return .didNotFire(
            SignalMiss(
                signal: .growthUnderPressure,
                detail: "footprint grew \(growth.formattedSigned()), but pressure stayed "
                    + "\(last.machine.pressure.label.lowercased()) and swap moved only "
                    + "\(swapGrowth.formattedSigned())"
            )
        )
    }

    /// S3 - the group became active around the time the machine got worse.
    ///
    /// Something already busy before the machine degraded does not fire this, which is what
    /// stops a long-running virtual machine being blamed for a later slowdown.
    func onsetCorrelation(
        samples: ArraySlice<GroupHistorySample>,
        includeMissDetails: Bool = true
    ) -> SignalOutcome {
        guard samples.count > 1 else {
            guard includeMissDetails else { return silentMiss(.onsetCorrelation) }
            return .didNotFire(
                SignalMiss(signal: .onsetCorrelation, detail: "not enough samples to locate an onset")
            )
        }
        guard let groupOnset = firstTransition(
            in: samples, predicate: { $0.cpuPercent >= thresholds.sustainedCPUPercent }
        ) else {
            guard includeMissDetails else { return silentMiss(.onsetCorrelation) }
            let wasAlreadyActive = samples.first!.cpuPercent >= thresholds.sustainedCPUPercent
            return .didNotFire(
                SignalMiss(
                    signal: .onsetCorrelation,
                    detail: wasAlreadyActive
                        ? "already busy when this window opened, so its onset does not correlate with "
                            + "anything that changed since"
                        : "never crossed the activity threshold in this window"
                )
            )
        }
        guard let machineOnset = firstTransition(
            in: samples, predicate: { $0.machine.isDegraded(thresholds: thresholds) }
        ) ?? firstSwapGrowthOnset(in: samples) else {
            guard includeMissDetails else { return silentMiss(.onsetCorrelation) }
            return .didNotFire(
                SignalMiss(signal: .onsetCorrelation, detail: "machine health did not degrade during this window")
            )
        }
        let separation = abs(groupOnset - machineOnset)
        if separation <= thresholds.onsetCorrelationWindow {
            return .fired(
                SignalHit(
                    signal: .onsetCorrelation,
                    detail: "became active \(Int(separation))s from the machine degrading, inside the "
                        + "\(Int(thresholds.onsetCorrelationWindow))s correlation window"
                )
            )
        }
        guard includeMissDetails else { return silentMiss(.onsetCorrelation) }
        return .didNotFire(
            SignalMiss(
                signal: .onsetCorrelation,
                detail: "became active \(Int(separation))s from the machine degrading, outside the "
                    + "\(Int(thresholds.onsetCorrelationWindow))s correlation window"
            )
        )
    }

    /// The uptime at which `predicate` first became true having been false in the sample
    /// immediately before.
    ///
    /// A transition, not merely a true value: a series that starts already true has no onset
    /// inside this window, which is exactly the distinction S3 rests on.
    private func firstTransition(
        in samples: ArraySlice<GroupHistorySample>,
        predicate: (GroupHistorySample) -> Bool
    ) -> Double? {
        guard let first = samples.first, samples.count > 1, !predicate(first) else { return nil }
        for sample in samples.dropFirst() where predicate(sample) {
            return sample.uptime
        }
        return nil
    }

    /// Swap beginning to grow also counts as machine health degrading, even when the pressure
    /// level has not moved and CPU is calm.
    private func firstSwapGrowthOnset(in samples: ArraySlice<GroupHistorySample>) -> Double? {
        guard let first = samples.first, samples.count > 1 else { return nil }
        let baseline = first.machine.swapUsed
        for sample in samples.dropFirst()
        where sample.machine.swapUsed - baseline >= thresholds.swapGrowthThreshold {
            return sample.uptime
        }
        return nil
    }

    /// S4 - two independent measurements agree, or the group dominates swap growth.
    ///
    /// Being top of one list is ordinary. Two independent lists agreeing is the point.
    func multipleSymptoms(
        group: ProcessGroup,
        context: RankingContext,
        includeMissDetails: Bool = true
    ) -> SignalOutcome {
        let inTopCPU = context.topByCPU.contains(group.groupID)
        let inTopGrowth = context.topByGrowth.contains(group.groupID)
        if inTopCPU && inTopGrowth {
            return .fired(
                SignalHit(
                    signal: .multipleSymptoms,
                    detail: "top \(thresholds.rankingDepth) by CPU and top \(thresholds.rankingDepth) "
                        + "by footprint growth at the same time"
                )
            )
        }
        if let share = context.swapAttributionShare[group.groupID], share > thresholds.swapAttributionFraction {
            let growth = context.windowGrowth[group.groupID] ?? .zero
            // A share above 100% is a real reading - the group grew by more than the machine
            // swapped - but it cannot be phrased as a percentage of the swap growth without
            // reading as arithmetic nonsense.
            let detail = share >= 1
                ? "its own footprint growth of \(growth.formatted()) exceeds the "
                    + "\(context.windowSwapGrowth.formatted()) of swap growth in this window"
                : "its own footprint growth accounts for \(Int(share * 100))% of the "
                    + "\(context.windowSwapGrowth.formatted()) of swap growth in this window"
            return .fired(SignalHit(signal: .multipleSymptoms, detail: detail))
        }
        guard includeMissDetails else { return silentMiss(.multipleSymptoms) }
        if !inTopCPU && !inTopGrowth {
            return .didNotFire(
                SignalMiss(
                    signal: .multipleSymptoms,
                    detail: "neither among the busiest by CPU nor the fastest-growing in this window"
                )
            )
        }
        let present = inTopCPU ? "among the busiest by CPU" : "among the fastest-growing"
        let absent = inTopCPU ? "not among the fastest-growing" : "not among the busiest by CPU"
        return .didNotFire(
            SignalMiss(
                signal: .multipleSymptoms,
                detail: "\(present) but \(absent) - one list alone is ordinary"
            )
        )
    }
}

/// Cross-group rankings and machine-wide movement, computed once per pass.
struct RankingContext: Sendable {
    let topByCPU: Set<String>
    let topByGrowth: Set<String>
    let swapAttributionShare: [String: Double]
    /// Each group's footprint movement across the window, kept so a firing signal can
    /// state the measurement it fired on rather than only its ratio.
    let windowGrowth: [String: ByteCount]
    let windowSwapGrowth: ByteCount
    let machineDegradedNow: Bool
    let machineDegradedFor: TimeInterval?
    let machineSwapGrowingNow: Bool

    init(
        groups: [ProcessGroup],
        windows: [String: ArraySlice<GroupHistorySample>],
        history: ProcessHistoryStore,
        thresholds: SuspicionThresholds
    ) {
        // Growth is measured over the window rather than tick to tick, so a single noisy
        // sample cannot promote a group into the ranking.
        var growthByGroup: [String: ByteCount] = [:]
        for group in groups {
            let samples = windows[group.groupID] ?? []
            guard let first = samples.first, let last = samples.last, samples.count > 1 else { continue }
            growthByGroup[group.groupID] = last.footprint - first.footprint
        }

        // Eligibility before ranking, in both lists.
        //
        // A ranking of idle groups is not a ranking of symptoms. Filtering by a magnitude floor
        // *before* taking the top N is what stops the three least-idle groups on a calm machine
        // from satisfying half of S4 - measured on a healthy machine, the unfloored version
        // produced a label every few seconds during ordinary browsing.
        topByCPU = Set(
            groups.filter { $0.cpuPercent >= thresholds.rankingCPUFloor }
                .sorted { $0.cpuPercent > $1.cpuPercent }
                .prefix(thresholds.rankingDepth)
                .map(\.groupID)
        )
        topByGrowth = Set(
            growthByGroup.filter { $0.value >= thresholds.rankingGrowthFloor }
                .sorted { $0.value > $1.value }
                .prefix(thresholds.rankingDepth)
                .map(\.key)
        )

        // Machine-wide swap movement, taken from the longest available series since every
        // group's samples carry the same machine reading.
        var swapGrowth = ByteCount.zero
        var degradedNow = false
        var degradedFor: TimeInterval?
        var swapGrowingNow = false
        if let reference = windows.values.max(by: { $0.count < $1.count }),
           let first = reference.first, let last = reference.last {
            swapGrowth = last.machine.swapUsed - first.machine.swapUsed
            degradedNow = last.machine.isDegraded(thresholds: thresholds)

            // How long the machine has been continuously degraded, walking back from now.
            var since: Double?
            for sample in reference.reversed() {
                guard sample.machine.isDegraded(thresholds: thresholds) else { break }
                since = sample.uptime
            }
            if let since, degradedNow { degradedFor = last.uptime - since }

            // "Swap is growing" is about the recent tail, not the whole window: swap that grew
            // four minutes ago and has been flat since is not a current symptom.
            let tailCutoff = last.uptime - thresholds.recentTailDuration
            if let tailStart = reference.first(where: { $0.uptime >= tailCutoff }) {
                swapGrowingNow =
                    last.machine.swapUsed - tailStart.machine.swapUsed >= thresholds.recentSwapGrowthThreshold
            }
        }
        windowSwapGrowth = swapGrowth
        machineDegradedNow = degradedNow || swapGrowingNow
        machineDegradedFor = degradedFor
        machineSwapGrowingNow = swapGrowingNow

        // Attribution is honest about what it is: the share of measured swap growth that this
        // group's own footprint growth could account for. It is a comparison of two measured
        // numbers, not a claim that the kernel swapped this group's pages.
        //
        // Both sides are floored for the same reason the two rankings above are. Without the
        // machine-side floor, four megabytes of ordinary swap noise makes a denominator that
        // any wandering group clears; without the group-side floor, the numerator is drift
        // rather than a symptom. A ratio of two immaterial numbers is not evidence, and the
        // rendered sentence - "accounts for 1250% of the 4 MB of swap growth" - said so.
        var shares: [String: Double] = [:]
        if swapGrowth >= thresholds.swapGrowthThreshold {
            for (groupID, growth) in growthByGroup where growth >= thresholds.rankingGrowthFloor {
                shares[groupID] = Double(growth.bytes) / Double(swapGrowth.bytes)
            }
        }
        swapAttributionShare = shares
        windowGrowth = growthByGroup
    }
}
