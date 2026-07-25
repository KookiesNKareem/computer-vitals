import Foundation

/// Every number the suspicion model turns on, in one place.
///
/// They are configurable only so tests can build a short window without waiting
/// five real minutes. The app always uses `.standard`.
public struct SuspicionThresholds: Sendable {
    /// Length of the rolling observation window.
    public var windowDuration: TimeInterval
    /// Nominal interval between samples.
    public var sampleInterval: TimeInterval
    /// A gap longer than this invalidates the window. Timers stop when the window is
    /// hidden or occluded, so history legitimately has holes; a hole means the window
    /// cannot be judged, not that it can be judged loosely.
    public var maximumGap: TimeInterval
    /// Cap on retained samples per group. In memory only, never persisted.
    public var maximumSamplesPerGroup: Int

    // S1 - sustained CPU.
    /// Share of one core the group must reach to count a sample as busy.
    public var sustainedCPUPercent: Double
    /// Fraction of the window's samples that must be busy.
    public var sustainedCPUCoverage: Double

    // S2 - growth under pressure.
    public var growthFractionThreshold: Double
    public var growthAbsoluteThreshold: ByteCount
    /// Swap growth across the window that counts as the machine's memory situation
    /// worsening, when the pressure level itself has not moved.
    public var swapGrowthThreshold: ByteCount

    // S3 - onset correlation.
    /// Maximum separation between the group becoming active and machine health
    /// degrading.
    public var onsetCorrelationWindow: TimeInterval

    // S4 - multiple symptoms.
    public var rankingDepth: Int
    /// Minimum group CPU to be *eligible* for the CPU ranking, as share of one core.
    ///
    /// Without a floor, "top 3 by CPU" is satisfied by the three least idle groups on a
    /// completely calm machine. A ranking has to be a ranking of symptoms to mean
    /// anything, so a group must be materially busy before its position counts.
    public var rankingCPUFloor: Double
    /// Minimum window growth to be eligible for the growth ranking.
    ///
    /// Same reasoning: a browser whose footprint wandered by thirty megabytes is not
    /// exhibiting a symptom, however it happens to rank.
    public var rankingGrowthFloor: ByteCount
    /// Share of the window's swap growth a group's own footprint growth must account
    /// for.
    public var swapAttributionFraction: Double

    // Machine health gate.
    /// Machine-wide CPU busy percentage that counts as degraded.
    public var machineBusyPercent: Double
    /// Swap growth over the recent tail that counts as "swap is growing".
    public var recentSwapGrowthThreshold: ByteCount
    /// How much of the window's tail counts as "recent" for that check.
    public var recentTailDuration: TimeInterval

    public static let standard = SuspicionThresholds(
        windowDuration: 300,
        sampleInterval: 2,
        maximumGap: 20,
        maximumSamplesPerGroup: 150,
        sustainedCPUPercent: 80,
        sustainedCPUCoverage: 0.80,
        growthFractionThreshold: 0.25,
        growthAbsoluteThreshold: .megabytes(500),
        swapGrowthThreshold: .megabytes(250),
        onsetCorrelationWindow: 60,
        rankingDepth: 3,
        rankingCPUFloor: 50,
        rankingGrowthFloor: .megabytes(250),
        swapAttributionFraction: 0.40,
        machineBusyPercent: 70,
        recentSwapGrowthThreshold: .megabytes(1),
        recentTailDuration: 30
    )

    public var expectedSampleCount: Int {
        max(1, Int((windowDuration / sampleInterval).rounded()))
    }
}
