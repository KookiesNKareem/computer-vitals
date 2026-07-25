import SwiftUI

/// The Computer Vitals design system.
///
/// The genre is dark industrial instrumentation: near-black ground, monospaced
/// numerals so digits align and never reflow, uppercase micro-labels, and one accent
/// hue doing the work. The identity is original - an electric cyan on near-black, our
/// own type scale, our own component structure.
///
/// ## Ink is deliberately bright
///
/// Every text tier is measured against the background and the faintest one still
/// clears 5:1, well past the 4.5:1 the guidelines ask for. `VitalsThemeTests` computes
/// the real WCAG contrast ratio for every tier and every status hue and fails the
/// build if any of them regresses, so "high-luminance hierarchy" is enforced rather
/// than intended.
public enum VitalsTheme {

    // MARK: - Ground

    /// The page ground. Near-black rather than black, so panels can sit above it.
    public static let background = Color(hex: 0x06080A)
    /// Panel fill, one step up from the ground.
    public static let panel = Color(hex: 0x0D1116)
    /// Panel fill when raised - rows, insets, the diagnostics detail surfaces.
    public static let panelRaised = Color(hex: 0x141A21)
    public static let hairline = Color(hex: 0x232C35)
    /// The unfilled part of a bar or gauge track.
    public static let track = Color(hex: 0x1B2129)

    // MARK: - Ink

    /// Body text and primary numbers.
    public static let ink = Color(hex: 0xF4F8FA)
    /// Secondary prose and table cells.
    public static let ink2 = Color(hex: 0xC3D2DA)
    /// Labels, captions, column headers.
    public static let ink3 = Color(hex: 0x93A6B1)
    /// The faintest tier. Used only for the quietest markers, and still readable.
    public static let ink4 = Color(hex: 0x7A8C97)

    // MARK: - Accent and status

    /// The product's own accent. Used for identity and for the primary metric.
    public static let brand = Color(hex: 0x3FE0F0)
    /// Healthy. Note that a healthy reading carries no *label* - only value and hue.
    public static let ok = Color(hex: 0x46D9A6)
    /// Worth attention.
    public static let warn = Color(hex: 0xF5B840)
    /// Genuinely scarce or degraded. Reserved, so it keeps meaning something.
    public static let critical = Color(hex: 0xFF7A72)

    // MARK: - Metrics

    /// Colour for a remaining-percentage reading, where low is bad.
    ///
    /// Colour is never the only carrier: anything exceptional also gets a word or a
    /// shape, and anything nominal gets no marker at all.
    public static func remainingColor(percent: Int) -> Color {
        if percent <= 10 { return critical }
        if percent <= 25 { return warn }
        return brand
    }

    /// Colour for a used-fraction reading, where high is bad.
    public static func usageColor(fraction: Double) -> Color {
        if fraction >= 0.90 { return critical }
        if fraction >= 0.75 { return warn }
        return brand
    }

    // MARK: - Type

    /// Numbers are always monospaced so a value changing every two seconds does not
    /// make the layout jump.
    public static func number(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    public static func label(_ size: CGFloat = 10, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    public static func text(_ size: CGFloat = 12, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    // MARK: - Metrics constants

    public enum Layout {
        /// Below this the two-column dashboard reflows to a single column.
        public static let twoColumnMinimumWidth: CGFloat = 720
        /// Below this the system readings collapse to a compact strip.
        public static let compactWidth: CGFloat = 460
        public static let windowMinimumWidth: CGFloat = 380
        public static let windowMinimumHeight: CGFloat = 420
        public static let defaultWidth: CGFloat = 1_040
        public static let defaultHeight: CGFloat = 680
        public static let panelCorner: CGFloat = 10
        public static let gutter: CGFloat = 14
    }
}

// MARK: - Colour helpers

extension Color {
    /// Builds a colour from a hex literal, which is how the tokens above are written so
    /// they can be read against the measured contrast table.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// WCAG relative luminance and contrast, so the palette can be tested rather than
/// eyeballed.
public enum Contrast {
    /// sRGB components in 0-1.
    public static func relativeLuminance(_ hex: UInt32) -> Double {
        func channel(_ raw: UInt32) -> Double {
            let value = Double(raw) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let red = channel((hex >> 16) & 0xFF)
        let green = channel((hex >> 8) & 0xFF)
        let blue = channel(hex & 0xFF)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// The WCAG contrast ratio between two colours, from 1:1 to 21:1.
    public static func ratio(_ foreground: UInt32, on background: UInt32) -> Double {
        let first = relativeLuminance(foreground)
        let second = relativeLuminance(background)
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// The hex values behind the theme tokens, so tests can measure the real palette
    /// rather than a copy of it that could drift.
    public enum Token {
        public static let background: UInt32 = 0x06080A
        public static let panel: UInt32 = 0x0D1116
        public static let panelRaised: UInt32 = 0x141A21
        public static let ink: UInt32 = 0xF4F8FA
        public static let ink2: UInt32 = 0xC3D2DA
        public static let ink3: UInt32 = 0x93A6B1
        public static let ink4: UInt32 = 0x7A8C97
        public static let brand: UInt32 = 0x3FE0F0
        public static let ok: UInt32 = 0x46D9A6
        public static let warn: UInt32 = 0xF5B840
        public static let critical: UInt32 = 0xFF7A72

        /// Every tier that carries text, for a sweep test.
        public static let inkTiers: [(name: String, value: UInt32)] = [
            ("ink", ink), ("ink2", ink2), ("ink3", ink3), ("ink4", ink4),
        ]

        public static let statusHues: [(name: String, value: UInt32)] = [
            ("brand", brand), ("ok", ok), ("warn", warn), ("critical", critical),
        ]

        /// Every surface text can sit on.
        public static let surfaces: [(name: String, value: UInt32)] = [
            ("background", background), ("panel", panel), ("panelRaised", panelRaised),
        ]
    }
}
