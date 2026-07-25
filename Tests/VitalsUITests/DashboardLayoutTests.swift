import XCTest

@testable import VitalsUI

/// The two-column split, measured rather than eyeballed.
///
/// "60/40" is only meaningful once it is clear what it is 60% *of*. It is the width the
/// columns actually receive - the measured content width, less the gap between the columns -
/// so the ratio holds at every window width instead of drifting as the fixed insets become a
/// smaller share of a wider window.
@MainActor
final class DashboardLayoutTests: XCTestCase {
    private let inset = VitalsTheme.Spacing.panel

    /// Content widths at and above the two-column threshold, including the default window size.
    private var contentWidths: [CGFloat] { [720, 900, 1_040, 1_440, 2_560] }

    func testTheColumnsSplitTheAvailableWidthSixtyForty() {
        for width in contentWidths {
            let columns = DashboardView.columnWidths(forContentWidth: width)
            let available = columns.quota + columns.system
            XCTAssertEqual(
                columns.quota / available, 0.6, accuracy: 0.0001,
                "quota should take 60% of the available width at \(width) pt"
            )
            XCTAssertEqual(
                columns.system / available, 0.4, accuracy: 0.0001,
                "system should take 40% of the available width at \(width) pt"
            )
        }
    }

    /// The columns plus the gap must be exactly the content width: no dead space, and nothing
    /// pushed past the trailing edge.
    func testTheColumnsAndTheirGapFillTheContentWidthExactly() {
        for width in contentWidths {
            let columns = DashboardView.columnWidths(forContentWidth: width)
            XCTAssertEqual(
                columns.quota + columns.system + inset, width, accuracy: 0.0001,
                "one gap should account for the rest of \(width) pt"
            )
        }
    }

    /// The ratio must not drift with width - the failure mode of splitting the window itself,
    /// where the fixed insets sit inside the ratio.
    func testTheRatioDoesNotDriftWithWidth() {
        let ratios = contentWidths.map { width -> CGFloat in
            let columns = DashboardView.columnWidths(forContentWidth: width)
            return columns.quota / (columns.quota + columns.system)
        }
        for ratio in ratios {
            XCTAssertEqual(ratio, ratios[0], accuracy: 0.0001, "the split must not vary by width")
        }
    }

    /// A permanent scroll bar narrows the content without changing the ratio, and must not push
    /// the columns past the trailing edge.
    func testAPermanentScrollBarNarrowsTheColumnsRatherThanOverflowing() {
        let scrollerWidth: CGFloat = 15
        for width in contentWidths {
            let full = DashboardView.columnWidths(forContentWidth: width)
            let inset = DashboardView.columnWidths(forContentWidth: width - scrollerWidth)
            XCTAssertLessThan(inset.quota, full.quota, "columns must shrink, not overflow")
            XCTAssertEqual(
                inset.quota / (inset.quota + inset.system), 0.6, accuracy: 0.0001,
                "the split must survive a permanent scroll bar"
            )
        }
    }

    /// A width narrower than the gap itself must not produce negative columns.
    func testAWidthNarrowerThanTheGapYieldsNoNegativeColumn() {
        let columns = DashboardView.columnWidths(forContentWidth: 0)
        XCTAssertEqual(columns.quota, 0)
        XCTAssertEqual(columns.system, 0)
    }

    /// The single-column and compact layouts stay width-driven, so the split applies only
    /// where two columns actually exist.
    func testTheSplitAppliesOnlyAboveTheTwoColumnThreshold() {
        XCTAssertLessThan(
            VitalsTheme.Layout.compactWidth,
            VitalsTheme.Layout.twoColumnMinimumWidth,
            "compact must be the narrower of the two breakpoints"
        )
        XCTAssertLessThan(
            VitalsTheme.Layout.windowMinimumWidth,
            VitalsTheme.Layout.compactWidth,
            "the window must be resizable into the compact layout"
        )
        XCTAssertEqual(
            VitalsTheme.Layout.quotaColumnFraction + VitalsTheme.Layout.systemColumnFraction,
            1,
            accuracy: 0.0001,
            "the two fractions must account for the whole available width"
        )
    }

    /// The measurement lags the geometry by one layout pass. A stale, larger measurement must
    /// never size the columns past the window they now sit in, or a continuous shrink drag
    /// shows one frame of clipped trailing content.
    func testAStaleWideMeasurementCannotOverflowTheWindow() {
        let windowWidth: CGFloat = 900
        let ceiling = windowWidth - inset * 2
        for stale in [ceiling + 1, ceiling + 40, 2_560] {
            let resolved = DashboardView.resolvedContentWidth(
                measured: stale, windowWidth: windowWidth
            )
            XCTAssertEqual(resolved, ceiling, accuracy: 0.0001, "a stale \(stale) pt measurement must clamp")
            let columns = DashboardView.columnWidths(forContentWidth: resolved)
            XCTAssertLessThanOrEqual(
                columns.quota + columns.system + inset, ceiling + 0.0001,
                "the columns and their gap must fit the live window"
            )
        }
    }

    /// The clamp must not undo what the measurement is for: a permanent scroll bar makes the
    /// real content narrower than the window, and that narrower value has to win.
    func testAMeasurementNarrowerThanTheWindowIsKept() {
        let windowWidth: CGFloat = 900
        let measured = windowWidth - inset * 2 - 15
        XCTAssertEqual(
            DashboardView.resolvedContentWidth(measured: measured, windowWidth: windowWidth),
            measured, accuracy: 0.0001
        )
    }

    /// Before the first measurement lands, the window less its two insets is the answer.
    func testTheFirstFrameFallsBackToTheWindowLessItsInsets() {
        XCTAssertEqual(
            DashboardView.resolvedContentWidth(measured: 0, windowWidth: 1_040),
            1_040 - inset * 2, accuracy: 0.0001
        )
        XCTAssertEqual(DashboardView.resolvedContentWidth(measured: 0, windowWidth: 0), 0)
        XCTAssertEqual(DashboardView.resolvedContentWidth(measured: 400, windowWidth: 0), 0)
    }

    /// The simplified dashboard earns its larger window through real content scale and
    /// whitespace, not by surrounding the old compact components with empty space.
    func testTheDashboardScaleRemainsReadableAndSpacious() {
        XCTAssertGreaterThanOrEqual(VitalsTheme.FontSize.micro, 12)
        XCTAssertGreaterThanOrEqual(VitalsTheme.FontSize.caption, 12)
        XCTAssertGreaterThanOrEqual(VitalsTheme.FontSize.body, 14)
        XCTAssertGreaterThanOrEqual(VitalsTheme.FontSize.rowValue, 17)
        XCTAssertGreaterThanOrEqual(VitalsTheme.FontSize.metric, 24)
        XCTAssertGreaterThanOrEqual(VitalsTheme.Spacing.row, 12)
        XCTAssertGreaterThanOrEqual(VitalsTheme.Spacing.element, 18)
        XCTAssertGreaterThanOrEqual(VitalsTheme.Spacing.panelPadding, 20)
        XCTAssertGreaterThanOrEqual(VitalsTheme.Spacing.cardPadding, 16)
        XCTAssertGreaterThanOrEqual(ControlMetrics.minimumHitHeight, 30)
    }
}
