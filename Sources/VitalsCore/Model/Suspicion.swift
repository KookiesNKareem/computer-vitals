import Foundation

/// The four signals the suspicion model can observe.
///
/// Each is evaluated over a rolling window of samples, on the summed values of a
/// process *group*, and either fires for the whole window or does not fire. There
/// is no partial credit, and size is never a signal.
public enum SuspicionSignal: String, CaseIterable, Sendable {
    /// Group CPU stayed at or above 80% of one core across at least 80% of the window.
    case sustainedCPU = "S1"
    /// Footprint grew materially *while* the machine's memory situation worsened.
    case growthUnderPressure = "S2"
    /// The group became active within 60s of machine health degrading.
    case onsetCorrelation = "S3"
    /// Two independent rankings agree, or the group dominates swap growth.
    case multipleSymptoms = "S4"

    public var code: String { rawValue }

    public var title: String {
        switch self {
        case .sustainedCPU: "Sustained CPU"
        case .growthUnderPressure: "Growth under pressure"
        case .onsetCorrelation: "Onset correlation"
        case .multipleSymptoms: "Multiple symptoms"
        }
    }

    /// What this signal is deliberately *not* enough to conclude on its own.
    public var limitation: String {
        switch self {
        case .sustainedCPU:
            "A single spike, a compile that finishes, or a burst during app launch never reaches 80% of the window."
        case .growthUnderPressure:
            "Growth alone does not fire. A cache filling up on a machine with headroom is normal behaviour."
        case .onsetCorrelation:
            "Something already busy before the machine degraded does not fire, which is what stops a long-running virtual machine being blamed for a later slowdown."
        case .multipleSymptoms:
            "Being top of one list is ordinary. Two independent lists agreeing is the point."
        }
    }
}

/// A signal that fired, carrying the measurement that made it fire.
///
/// A verdict is never a bare label. Every label shows its firing signals with
/// their measured values so the user can disagree with it.
public struct SignalHit: Sendable, Equatable, Identifiable {
    public let signal: SuspicionSignal
    /// The measured evidence, e.g. "CPU at or above 80% of a core in 142 of 150 samples, peak 310%".
    public let detail: String

    public var id: String { signal.rawValue }

    public init(signal: SuspicionSignal, detail: String) {
        self.signal = signal
        self.detail = detail
    }
}

/// A signal that was evaluated and did *not* fire, with the reason.
///
/// This is what lets the product clear a large healthy process explicitly
/// instead of staying silent about it. A model that cannot clear a large healthy
/// process has not earned the right to accuse a small unhealthy one.
public struct SignalMiss: Sendable, Equatable, Identifiable {
    public let signal: SuspicionSignal
    public let detail: String

    public var id: String { signal.rawValue }

    public init(signal: SuspicionSignal, detail: String) {
        self.signal = signal
        self.detail = detail
    }
}

/// The result of evaluating one signal.
///
/// Both outcomes carry their measurement. A signal that did not fire is as
/// load-bearing as one that did: it is how the product clears a large healthy
/// process by name instead of staying silent about it.
public enum SignalOutcome: Sendable {
    case fired(SignalHit)
    case didNotFire(SignalMiss)
}

/// The observation window a verdict was measured over.
public struct ObservationWindow: Sendable, Equatable {
    public let duration: TimeInterval
    public let sampleCount: Int
    public let expectedSampleCount: Int
    /// False after a sampling gap longer than the tolerance, which happens
    /// legitimately whenever the window is hidden and the timers stop.
    public let isComplete: Bool

    public init(duration: TimeInterval, sampleCount: Int, expectedSampleCount: Int, isComplete: Bool) {
        self.duration = duration
        self.sampleCount = sampleCount
        self.expectedSampleCount = expectedSampleCount
        self.isComplete = isComplete
    }

    /// "window 5m 00s · complete"
    public var description: String {
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        let span = minutes > 0 ? String(format: "%dm %02ds", minutes, seconds) : "\(seconds)s"
        return "window \(span) · \(isComplete ? "complete" : "incomplete")"
    }
}

/// Why no verdict is being offered.
public enum SuppressionReason: Sendable, Equatable {
    /// A sampling gap invalidated the window. All labels stay suppressed until a
    /// full window has been rebuilt.
    case incompleteWindow
    /// Not enough history yet - the app has not been watching for a full window.
    case tooYoung(observed: TimeInterval, required: TimeInterval)
    /// The group is gone. Its history is dropped rather than left to mislead.
    case exited

    public var explanation: String {
        switch self {
        case .incompleteWindow:
            "Sampling paused, so this window is incomplete. Assessments resume once a full window has been observed."
        case let .tooYoung(observed, required):
            "Watching for \(Int(observed))s of the \(Int(required))s needed before any assessment."
        case .exited:
            "This process has exited."
        }
    }
}

/// The verdict on one process group.
///
/// The product says "strong suspicion", never "cause". Nothing here ever leads to
/// an action: Computer Vitals does not kill, suspend, renice, quit, or throttle
/// anything.
public enum Suspicion: Sendable, Equatable {
    /// Evaluated over a complete window and nothing fired.
    case none
    /// Exactly one signal, or two while machine health is still nominal. An
    /// invitation to look, not a verdict.
    case worthChecking(reasons: [SignalHit], window: ObservationWindow)
    /// Two or more independent signals, sustained across the full window, while
    /// the machine is measurably degraded.
    case strong(reasons: [SignalHit], window: ObservationWindow)
    /// No assessment is possible or valid right now.
    case suppressed(SuppressionReason)

    public var reasons: [SignalHit] {
        switch self {
        case let .worthChecking(reasons, _), let .strong(reasons, _): reasons
        case .none, .suppressed: []
        }
    }

    public var window: ObservationWindow? {
        switch self {
        case let .worthChecking(_, window), let .strong(_, window): window
        case .none, .suppressed: nil
        }
    }

    /// The words shown in the product. Never "cause", never "responsible for".
    public var label: String? {
        switch self {
        case .strong: "Strong suspicion"
        case .worthChecking: "Worth checking"
        case .none, .suppressed: nil
        }
    }

    public var isStrong: Bool {
        if case .strong = self { return true }
        return false
    }

    public var hasLabel: Bool { label != nil }
}

/// A group that was evaluated and deliberately cleared, with the reasons each
/// signal failed. Shown for the largest groups so the biggest process on the
/// machine is visibly considered rather than silently ignored.
public struct ClearedGroup: Sendable, Identifiable {
    public let groupID: String
    public let displayName: String
    public let footprint: ByteCount
    public let misses: [SignalMiss]

    public var id: String { groupID }

    public init(groupID: String, displayName: String, footprint: ByteCount, misses: [SignalMiss]) {
        self.groupID = groupID
        self.displayName = displayName
        self.footprint = footprint
        self.misses = misses
    }
}

/// Everything the suspicion engine concluded in one evaluation pass.
public struct SuspicionReport: Sendable {
    /// Verdicts by group ID, for groups that earned a label.
    public let verdicts: [String: Suspicion]
    /// Large groups explicitly cleared, most significant first.
    public let cleared: [ClearedGroup]
    public let window: ObservationWindow
    /// Whether machine health is currently degraded - the gate strong suspicion requires.
    public let machineDegraded: Bool
    /// How long the machine has been degraded, when it is.
    public let machineDegradedFor: TimeInterval?

    public init(
        verdicts: [String: Suspicion],
        cleared: [ClearedGroup],
        window: ObservationWindow,
        machineDegraded: Bool,
        machineDegradedFor: TimeInterval?
    ) {
        self.verdicts = verdicts
        self.cleared = cleared
        self.window = window
        self.machineDegraded = machineDegraded
        self.machineDegradedFor = machineDegradedFor
    }

    public static let empty = SuspicionReport(
        verdicts: [:],
        cleared: [],
        window: ObservationWindow(duration: 0, sampleCount: 0, expectedSampleCount: 0, isComplete: false),
        machineDegraded: false,
        machineDegradedFor: nil
    )

    /// Every labelled verdict, resolved to a name and in the one order the product shows
    /// them.
    ///
    /// Both surfaces that present labels read this: the daily window's single banner and
    /// the diagnostics list. Ordering them here rather than at each surface is what stops
    /// the two disagreeing about which group is worse - they ranked by different keys once,
    /// and the banner named one group while the list led with another.
    ///
    /// Strongest first, then by display name, then by group ID. The tie-break is
    /// load-bearing rather than cosmetic: `verdicts` is a dictionary rebuilt every tick, so
    /// an order that depended on iteration let the banner flip between equally ranked
    /// groups with no change in the evidence underneath it.
    public func labelled(in groups: [ProcessGroup]) -> [LabelledSuspicion] {
        let labelledVerdicts = verdicts.filter { $0.value.hasLabel }
        guard !labelledVerdicts.isEmpty else { return [] }
        return labelledVerdicts
            .map { groupID, suspicion in
                LabelledSuspicion(
                    groupID: groupID,
                    // A verdict for a group that has since left the survey keeps its
                    // identity rather than vanishing, on both surfaces alike.
                    displayName: groups.first { $0.groupID == groupID }?.titleWithCount ?? groupID,
                    suspicion: suspicion
                )
            }
            .sorted { lhs, rhs in
                (lhs.suspicion.isStrong ? 0 : 1, lhs.displayName, lhs.groupID)
                    < (rhs.suspicion.isStrong ? 0 : 1, rhs.displayName, rhs.groupID)
            }
    }

    /// The single highest verdict, which is all the daily window shows.
    public func headline(in groups: [ProcessGroup]) -> LabelledSuspicion? {
        labelled(in: groups).first
    }
}

/// One labelled verdict, resolved to the name the product shows for it.
public struct LabelledSuspicion: Sendable, Equatable, Identifiable {
    public let groupID: String
    public let displayName: String
    public let suspicion: Suspicion

    public var id: String { groupID }

    public init(groupID: String, displayName: String, suspicion: Suspicion) {
        self.groupID = groupID
        self.displayName = displayName
        self.suspicion = suspicion
    }
}
