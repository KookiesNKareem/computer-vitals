import SwiftUI
import VitalsCore

/// How much attention a reading deserves.
///
/// This is the single source of truth for severity in the product. Every gauge, rail,
/// value, marker, banner, and callout resolves its treatment through here, so the same
/// state cannot appear with conflicting meanings in two different views.
///
/// ## The rules it encodes
///
/// - **A healthy reading is calm.** It gets no marker, no word, and no status hue - the
///   value and its position already say it. There are no repeated `OK` chips anywhere in
///   this product.
/// - **The accent is for attention, not alarm.** A machine running its cores hard is
///   working, not failing, so heavy CPU is accent-coloured rather than amber.
/// - **Amber means something is genuinely wrong**, and coral is reserved for a condition
///   that is actually critical, so it keeps meaning something.
/// - **Colour is never the only signal.** Anything past calm carries a symbol and a
///   spoken word as well as a hue.
public enum Severity: Int, Comparable, CaseIterable, Sendable {
    /// Nominal. Deliberately unmarked.
    case calm
    /// Worth noticing. Not a problem.
    case notable
    /// Genuinely wrong.
    case warning
    /// Critical.
    case critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The text alternative, so severity is never conveyed by hue alone. Nil for calm,
    /// because a healthy reading needs no label.
    public var word: String? {
        switch self {
        case .calm: nil
        case .notable: "elevated"
        case .warning: "warning"
        case .critical: "critical"
        }
    }

    /// The shape that accompanies the hue.
    public var symbolName: String? {
        switch self {
        case .calm: nil
        case .notable: "arrow.up.right"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }
}

// MARK: - Thresholds
//
// These map a measured value to a severity. They do not invent or move any metric
// threshold: the quota bands, the memory-pressure levels, and the disk bar are the ones
// the product already used, and `DiskCapacity.isCritical` still owns the disk rule
// outright. What is decided here is only how a given state is *presented*.

extension Severity {
    /// Quota remaining, where low is bad.
    public static func quotaRemaining(percent: Int) -> Severity {
        if percent <= 10 { return .critical }
        if percent <= 25 { return .warning }
        return .calm
    }

    /// Machine CPU utilisation.
    ///
    /// Never warning or critical. A Mac using all its cores is doing what it was asked to
    /// do; painting that amber would be crying wolf, and it is memory pressure - not
    /// CPU - that indicates the machine is actually struggling.
    public static func cpuUtilisation(busyPercent: Double?) -> Severity {
        guard let busyPercent else { return .calm }
        return busyPercent >= 75 ? .notable : .calm
    }

    /// Memory.
    ///
    /// Driven by pressure rather than used percentage. Raw used% on macOS reads alarmingly
    /// high while the machine is completely healthy, so using it here would mark almost
    /// every Mac as a problem.
    public static func memory(pressure: MemoryPressure) -> Severity {
        switch pressure {
        case .nominal: .calm
        case .warning: .warning
        case .critical: .critical
        }
    }

    /// Battery.
    ///
    /// A low battery on mains power is not a problem - it is charging.
    public static func battery(percent: Int, isCharging: Bool) -> Severity {
        guard !isCharging else { return .calm }
        if percent <= 10 { return .critical }
        if percent <= 20 { return .warning }
        return .calm
    }

    /// Disk. The threshold itself lives on `DiskCapacity`, which the daily window also
    /// uses to decide whether the row exists at all.
    public static func disk(_ capacity: DiskCapacity) -> Severity {
        capacity.isCritical ? .critical : .calm
    }

    /// A process assessment.
    public static func suspicion(_ suspicion: Suspicion) -> Severity {
        switch suspicion {
        case .strong: .critical
        case .worthChecking: .warning
        case .none, .suppressed: .calm
        }
    }

    /// Data freshness. Anything on screen that is not current is a warning, because the
    /// alternative is presenting a retained value as live.
    public static func freshness(_ freshness: Freshness) -> Severity {
        freshness.isDegraded ? .warning : .calm
    }

    /// A module that is degraded, retained, or unavailable.
    public static func module(_ status: ModuleStatus) -> Severity {
        switch status {
        case .fresh, .loading: .calm
        case .stale, .rateLimited: .warning
        // Neither of these is a fault. A signed-out provider and an uninstalled tool are
        // states to explain, not to alarm about.
        case .signedOut, .unavailable: .notable
        }
    }

    /// One provider's own reported status, inside a run that may otherwise have succeeded.
    ///
    /// Mirrors `module(_:)`, because the question is the same one card-sized: a reading the
    /// tool will not vouch for as current is a warning, and being signed out is a state to
    /// explain rather than a fault.
    public static func providerStatus(_ status: QuotaProviderStatus) -> Severity {
        switch status {
        case .fresh: .calm
        // Unattested sits with the other unvouched readings rather than with signed out:
        // figures are on screen, and the reader has to know not to decide on them.
        case .stale, .rateLimited, .failed, .unattested: .warning
        case .authRequired: .notable
        }
    }

    /// Footprint movement. Growth is worth noticing, which is exactly `notable` - it is
    /// the earliest visible sign of a runaway, and it is also completely normal.
    public static func growth(_ marker: GrowthMarker) -> Severity {
        switch marker {
        case .growing: .notable
        case .steady, .shrinking: .calm
        }
    }
}

// MARK: - Style resolution

/// The resolved appearance of a severity, in the current palette.
public struct SeverityStyle: Equatable {
    public let tint: Color
    /// Fill for a banner or callout behind that tint.
    public let wash: Color
    /// Border for the same.
    public let border: Color
    public let symbolName: String?
    /// Whether the symbol should be drawn. Calm never draws one; `notable` draws one only
    /// when the reader has asked not to depend on colour.
    public let showsSymbol: Bool
}

extension Severity {
    /// - Parameter differentiateWithoutColor: the accessibility setting. When on, even
    ///   `notable` earns its shape, so no state is distinguished by hue alone.
    public func style(
        palette: VitalsPalette,
        differentiateWithoutColor: Bool = false
    ) -> SeverityStyle {
        let tint: Color
        switch self {
        case .calm: tint = palette.ink
        case .notable: tint = palette.accent
        case .warning: tint = palette.warning
        case .critical: tint = palette.critical
        }
        return SeverityStyle(
            tint: tint,
            wash: tint.opacity(self == .calm ? 0 : 0.10),
            border: tint.opacity(self == .calm ? 0 : 0.35),
            symbolName: symbolName,
            showsSymbol: self >= .warning || (self == .notable && differentiateWithoutColor)
        )
    }

    /// The hue for a rail or gauge fill.
    ///
    /// A calm reading keeps the product's accent here rather than going neutral: the rails
    /// and gauges are the identity of the interface, and draining them of colour when
    /// everything is fine would leave the window grey exactly when it should look healthy.
    /// The *value* beside the rail is what goes neutral when calm.
    public func fillColor(palette: VitalsPalette) -> Color {
        switch self {
        case .calm: palette.accent
        case .notable: palette.accent
        case .warning: palette.warning
        case .critical: palette.critical
        }
    }
}
