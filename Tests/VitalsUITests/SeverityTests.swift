import VitalsCore
import XCTest

@testable import VitalsUI

/// Severity thresholds and state-to-style mapping.
///
/// Severity is the single source of truth for how a reading is presented, so these tests
/// pin both halves: the boundary each threshold fires at, and the treatment each level
/// resolves to. Together they are what stops the same state appearing with two different
/// meanings in two different views.
final class SeverityTests: XCTestCase {

    // MARK: - Thresholds, at their exact boundaries

    func testQuotaRemainingBands() {
        // Critical at and below 10, warning at and below 25, calm above.
        XCTAssertEqual(Severity.quotaRemaining(percent: 0), .critical)
        XCTAssertEqual(Severity.quotaRemaining(percent: 10), .critical)
        XCTAssertEqual(Severity.quotaRemaining(percent: 11), .warning)
        XCTAssertEqual(Severity.quotaRemaining(percent: 25), .warning)
        XCTAssertEqual(Severity.quotaRemaining(percent: 26), .calm)
        XCTAssertEqual(Severity.quotaRemaining(percent: 100), .calm)
    }

    /// A Mac using all its cores is working, not failing. CPU must never reach warning,
    /// however busy it gets - it is memory pressure that says the machine is struggling.
    func testCPUUtilisationNeverEscalatesPastNotable() {
        XCTAssertEqual(Severity.cpuUtilisation(busyPercent: 0), .calm)
        XCTAssertEqual(Severity.cpuUtilisation(busyPercent: 74.9), .calm)
        XCTAssertEqual(Severity.cpuUtilisation(busyPercent: 75), .notable)
        XCTAssertEqual(Severity.cpuUtilisation(busyPercent: 100), .notable)
        for percent in stride(from: 0.0, through: 100.0, by: 5) {
            XCTAssertLessThanOrEqual(
                Severity.cpuUtilisation(busyPercent: percent), .notable,
                "CPU at \(percent)% must not be presented as a fault"
            )
        }
    }

    /// No reading at all is calm, not a problem. The first tick after launch has no delta.
    func testAbsentCPUReadingIsCalm() {
        XCTAssertEqual(Severity.cpuUtilisation(busyPercent: nil), .calm)
    }

    func testMemorySeverityFollowsPressureNotUsedPercentage() {
        XCTAssertEqual(Severity.memory(pressure: .nominal), .calm)
        XCTAssertEqual(Severity.memory(pressure: .warning), .warning)
        XCTAssertEqual(Severity.memory(pressure: .critical), .critical)
    }

    /// A low battery on mains power is charging, not failing.
    func testBatterySeverityIgnoresChargeLevelWhileCharging() {
        XCTAssertEqual(Severity.battery(percent: 3, isCharging: true), .calm)
        XCTAssertEqual(Severity.battery(percent: 3, isCharging: false), .critical)
        XCTAssertEqual(Severity.battery(percent: 10, isCharging: false), .critical)
        XCTAssertEqual(Severity.battery(percent: 11, isCharging: false), .warning)
        XCTAssertEqual(Severity.battery(percent: 20, isCharging: false), .warning)
        XCTAssertEqual(Severity.battery(percent: 21, isCharging: false), .calm)
    }

    /// The disk threshold is owned by the core model, which the daily window also uses to
    /// decide whether the row exists. Presentation must not hold a second copy of it.
    func testDiskSeverityDefersToTheCoreThreshold() {
        let total = ByteCount.gigabytes(1_000)
        let healthy = DiskCapacity(volumeName: "T", total: total, available: .gigabytes(400))
        let full = DiskCapacity(volumeName: "T", total: total, available: .gigabytes(50))
        XCTAssertEqual(Severity.disk(healthy), .calm)
        XCTAssertEqual(Severity.disk(full), .critical)
        XCTAssertEqual(Severity.disk(full), full.isCritical ? .critical : .calm)
    }

    func testSuspicionSeverityMapping() {
        let window = ObservationWindow(
            duration: 300, sampleCount: 150, expectedSampleCount: 150, isComplete: true
        )
        XCTAssertEqual(Severity.suspicion(.none), .calm)
        XCTAssertEqual(Severity.suspicion(.suppressed(.incompleteWindow)), .calm)
        XCTAssertEqual(Severity.suspicion(.worthChecking(reasons: [], window: window)), .warning)
        XCTAssertEqual(Severity.suspicion(.strong(reasons: [], window: window)), .critical)
    }

    func testFreshnessSeverity() {
        let fresh = Freshness(systemAge: 2, quotaAge: 30, systemStale: false, quotaStale: false)
        let stale = Freshness(systemAge: 2, quotaAge: 900, systemStale: false, quotaStale: true)
        XCTAssertEqual(Severity.freshness(fresh), .calm)
        XCTAssertEqual(Severity.freshness(stale), .warning)
    }

    /// A signed-out provider and an uninstalled tool are states to explain, not faults to
    /// alarm about, so neither reaches warning.
    func testAbsenceIsNotifiableButNotAFault() {
        XCTAssertEqual(Severity.module(.fresh), .calm)
        XCTAssertEqual(Severity.module(.loading), .calm)
        XCTAssertEqual(Severity.module(.signedOut), .notable)
        XCTAssertEqual(Severity.module(.unavailable(.toolMissing)), .notable)
        XCTAssertEqual(Severity.module(.unavailable(.notPresent)), .notable)
        XCTAssertEqual(Severity.module(.stale(.timedOut)), .warning)
        XCTAssertEqual(Severity.module(.rateLimited(retryAt: nil)), .warning)
    }

    /// One provider's own trouble inside an otherwise successful run reads exactly as the
    /// module-level equivalent, so the same state cannot mean two things on one window.
    func testAProvidersOwnStatusReadsLikeTheModuleEquivalent() {
        XCTAssertEqual(Severity.providerStatus(.fresh), .calm)
        XCTAssertEqual(Severity.providerStatus(.authRequired), .notable)
        XCTAssertEqual(Severity.providerStatus(.stale), .warning)
        XCTAssertEqual(Severity.providerStatus(.rateLimited), .warning)
        XCTAssertEqual(Severity.providerStatus(.failed), .warning)
    }

    /// Growth is the earliest sign of a runaway and also completely normal, which is exactly
    /// what `notable` means. It must not be amber.
    func testGrowthIsNotableRatherThanAWarning() {
        XCTAssertEqual(Severity.growth(.growing), .notable)
        XCTAssertEqual(Severity.growth(.steady), .calm)
        XCTAssertEqual(Severity.growth(.shrinking), .calm)
    }

    // MARK: - State to style

    /// A healthy reading gets no marker and no word. This is the rule that keeps the
    /// dashboard from becoming a field of status chips.
    func testCalmCarriesNoMarkerAndNoWord() {
        let style = Severity.calm.style(palette: .standard)
        XCTAssertNil(Severity.calm.word)
        XCTAssertNil(style.symbolName)
        XCTAssertFalse(style.showsSymbol)
        XCTAssertEqual(style.tint, VitalsPalette.standard.ink, "a calm value is neutral, not accented")
    }

    /// Anything past calm carries a shape and a word as well as a hue, so no state is
    /// distinguished by colour alone.
    func testEverySeverityPastCalmHasAShapeAndAWord() {
        for severity in [Severity.warning, .critical] {
            let style = severity.style(palette: .standard)
            XCTAssertNotNil(severity.word, "\(severity) needs a text alternative")
            XCTAssertNotNil(style.symbolName, "\(severity) needs a shape")
            XCTAssertTrue(style.showsSymbol, "\(severity) must draw its shape by default")
        }
    }

    /// Differentiate Without Color promotes `notable` to also draw its shape, so the one
    /// level that is normally hue-only stops being hue-only.
    func testDifferentiateWithoutColorGivesNotableItsShape() {
        let normal = Severity.notable.style(palette: .standard, differentiateWithoutColor: false)
        XCTAssertFalse(normal.showsSymbol)

        let differentiated = Severity.notable.style(palette: .standard, differentiateWithoutColor: true)
        XCTAssertTrue(differentiated.showsSymbol)
        XCTAssertNotNil(differentiated.symbolName)

        // Calm stays unmarked either way: there is nothing to differentiate.
        XCTAssertFalse(Severity.calm.style(palette: .standard, differentiateWithoutColor: true).showsSymbol)
    }

    func testSeverityLevelsResolveToDistinctTints() {
        let tints = Severity.allCases.map { $0.style(palette: .standard).tint }
        XCTAssertEqual(Set(tints).count, Severity.allCases.count, "each level must be visually distinct")
    }

    /// Amber and coral are reserved. If every level mapped to a status hue they would stop
    /// meaning anything.
    func testWarningAndCriticalUseTheReservedHues() {
        XCTAssertEqual(Severity.warning.style(palette: .standard).tint, VitalsPalette.standard.warning)
        XCTAssertEqual(Severity.critical.style(palette: .standard).tint, VitalsPalette.standard.critical)
        XCTAssertEqual(Severity.notable.style(palette: .standard).tint, VitalsPalette.standard.accent)
    }

    /// The rails and gauges keep the product's accent when calm: draining them of colour
    /// when everything is fine would leave the window grey exactly when it is healthiest.
    func testRailsKeepTheAccentWhenCalmWhileValuesGoNeutral() {
        XCTAssertEqual(Severity.calm.fillColor(palette: .standard), VitalsPalette.standard.accent)
        XCTAssertEqual(Severity.calm.style(palette: .standard).tint, VitalsPalette.standard.ink)
        XCTAssertEqual(Severity.warning.fillColor(palette: .standard), VitalsPalette.standard.warning)
        XCTAssertEqual(Severity.critical.fillColor(palette: .standard), VitalsPalette.standard.critical)
    }

    func testCalmHasNoWashOrBorderSoItDrawsNoContainer() {
        let style = Severity.calm.style(palette: .standard)
        XCTAssertEqual(style.wash, VitalsPalette.standard.ink.opacity(0))
        XCTAssertEqual(style.border, VitalsPalette.standard.ink.opacity(0))
    }

    func testStyleFollowsTheSuppliedPalette() {
        XCTAssertEqual(
            Severity.warning.style(palette: .highContrast).tint, VitalsPalette.highContrast.warning
        )
        XCTAssertNotEqual(
            Severity.warning.style(palette: .standard).tint,
            Severity.warning.style(palette: .highContrast).tint
        )
    }

    func testSeverityIsOrdered() {
        XCTAssertLessThan(Severity.calm, Severity.notable)
        XCTAssertLessThan(Severity.notable, Severity.warning)
        XCTAssertLessThan(Severity.warning, Severity.critical)
    }

    // MARK: - A row never says the severity twice

    /// Memory pressure renders as "Warning"/"Critical", which is the severity's own
    /// vocabulary, so the badge beside it would print the word a second time. The rule that
    /// suppresses the duplicate lives on the row, not at that one call site.
    func testMemoryPressureValuesAreRecognisedAsStatingTheirSeverity() {
        for pressure in [MemoryPressure.warning, .critical] {
            XCTAssertTrue(
                MachineContextPanel.valueStatesSeverity(
                    pressure.label, severity: Severity.memory(pressure: pressure)
                ),
                "\(pressure.label) beside its badge would read the severity word twice"
            )
        }
    }

    /// Machine health and the other rows keep their badge: their values are not severity
    /// words, so nothing is repeated.
    func testValuesThatAreNotSeverityWordsKeepTheirBadge() {
        XCTAssertFalse(MachineContextPanel.valueStatesSeverity("Degraded", severity: .warning))
        XCTAssertFalse(MachineContextPanel.valueStatesSeverity("Nominal", severity: .calm))
        XCTAssertFalse(MachineContextPanel.valueStatesSeverity("94% used", severity: .critical))
        XCTAssertFalse(MachineContextPanel.valueStatesSeverity("—", severity: .calm))
        // Not the same severity: the word still has to be shown.
        XCTAssertFalse(MachineContextPanel.valueStatesSeverity("Warning", severity: .critical))
    }
}
