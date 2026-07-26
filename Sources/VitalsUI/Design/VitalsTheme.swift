import SwiftUI

/// Type scale, spacing rhythm, and layout breakpoints.
///
/// Colour lives in `VitalsPalette` and severity in `Severity`; this holds everything that
/// does not change with the reader's contrast setting.
///
/// The genre is quiet modern instrumentation: monospaced numerals so digits align and
/// never reflow, lightly tracked labels, hairline structure, and enough whitespace that
/// the live values remain readable without becoming visually heavy.
public enum VitalsTheme {

    // MARK: - Type
    //
    // Two families only. Numbers are always monospaced, so a value changing every two
    // seconds cannot make the layout jump; prose is always the system face.

    /// A measured value.
    public static func number(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// An uppercase tracked micro-label.
    public static func label(_ size: CGFloat = FontSize.micro, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Prose.
    public static func text(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// The type scale, named so a call site says what a size *is* rather than a number.
    public enum FontSize {
        /// Panel titles and micro-labels.
        public static let micro: CGFloat = 12
        /// Captions and supporting detail.
        public static let caption: CGFloat = 12
        /// Secondary prose and table cells.
        public static let body: CGFloat = 14
        /// A card's own title.
        public static let cardTitle: CGFloat = 18
        /// A row's measured value.
        public static let rowValue: CGFloat = 17
        /// A system reading's headline number.
        public static let metric: CGFloat = 25
        /// The number inside a ring gauge.
        public static let gauge: CGFloat = 23
    }

    /// Letter spacing for the uppercase labels, in one place so it is uniform.
    public enum Tracking {
        public static let label: CGFloat = 1.2
        public static let panelTitle: CGFloat = 1.4
        public static let tight: CGFloat = 0.8
    }

    // MARK: - Spacing
    //
    // A single rhythm. Every gap in the product is one of these, which is what keeps the
    // vertical cadence even between panels that were written at different times.

    public enum Spacing {
        /// Between a label and the value it describes.
        public static let hairline: CGFloat = 4
        /// Within a row.
        public static let tight: CGFloat = 8
        /// Between rows inside a card.
        public static let row: CGFloat = 13
        /// Between elements inside a panel.
        public static let element: CGFloat = 18
        /// Between panels.
        public static let panel: CGFloat = 20
        /// Panel interior padding.
        public static let panelPadding: CGFloat = 20
        /// Card interior padding, one step in from the panel.
        public static let cardPadding: CGFloat = 17
    }

    // MARK: - Layout

    public enum Layout {
        /// Below this the dashboard reflows from two columns to one.
        public static let twoColumnMinimumWidth: CGFloat = 720
        /// The two-column split, measured on the width left after the window insets and the
        /// gap between the columns - not on the window, so the ratio is exactly what it says.
        /// Quota is the question the app exists to answer and gets the larger share; system
        /// health is read at a glance and needs less.
        public static let quotaColumnFraction: CGFloat = 0.6
        public static var systemColumnFraction: CGFloat { 1 - quotaColumnFraction }
        /// Below this the system readings collapse to a compact strip.
        public static let compactWidth: CGFloat = 460
        public static let windowMinimumWidth: CGFloat = 380
        public static let windowMinimumHeight: CGFloat = 420
        public static let defaultWidth: CGFloat = 1_040
        public static let defaultHeight: CGFloat = 720
        public static let diagnosticsWidth: CGFloat = 960
        public static let diagnosticsHeight: CGFloat = 760

        /// Corner radii, nested one step in at each level so a card inside a panel does not
        /// look like it has the same radius by accident.
        public static let panelCorner: CGFloat = 9
        public static let cardCorner: CGFloat = 7
        public static let insetCorner: CGFloat = 6

        /// Numeric column widths, so the CPU and footprint columns line up between the daily
        /// window and diagnostics.
        public static let cpuColumnWidth: CGFloat = 58
        public static let cpuColumnWidthCompact: CGFloat = 48
        public static let footprintColumnWidth: CGFloat = 78
        public static let footprintColumnWidthCompact: CGFloat = 64
        public static let growthColumnWidth: CGFloat = 18

        /// The ring gauge.
        public static let gaugeDiameter: CGFloat = 72
        public static let gaugeLineWidth: CGFloat = 4
        /// Rail thickness, identical for quota and system readings.
        public static let railHeight: CGFloat = 3
        /// The marker rule down the leading edge of a reading that is not current. A hair
        /// over the structural hairline so it registers as a mark rather than as a border,
        /// and no thicker, because it sits beside figures rather than in front of them.
        public static let markerRuleWidth: CGFloat = 2
    }
}
