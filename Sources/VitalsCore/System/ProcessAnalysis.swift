import Foundation

/// Whether process enumeration and suspicion evaluation take part in ordinary sampling.
///
/// Every surface that rendered process groups or their verdicts - the dashboard's
/// process panel and the diagnostics window - is dormant, so the work behind them is
/// disconnected from the sampling tick rather than computed and discarded. Enumerating
/// every process, grouping it, and evaluating S1-S4 is the most expensive thing a pass
/// does; paying for it on a timer to feed a surface nobody can open is cost without a
/// reader. See [docs/ARCHITECTURE.md](../../../docs/ARCHITECTURE.md#dormant-surfaces).
///
/// This is the single switch, and it is deliberately not a user preference: the
/// implementation, the suspicion corpus, `vitals-probe`, and their tests are all
/// untouched and still exercised, so restoring the surface means turning this back on
/// and re-attaching the view - not rebuilding the engine. Callers that need the dormant
/// path - the tests that cover it, and `vitals-probe processes` and `watch`, which exist
/// to check the implementation against a real machine - pass `true` explicitly rather
/// than depending on this default.
public enum ProcessAnalysis {
    /// False while every surface that consumes process groups and suspicion is dormant.
    public static let participatesInSampling = false
}
