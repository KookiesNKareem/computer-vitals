import SwiftUI

/// The resolved colour set for the interface.
///
/// A value rather than a set of static constants, so the whole surface can be swapped
/// when the reader has asked for increased contrast. Views read it from the environment
/// and never reach for a raw colour, which is what makes the contrast guarantee hold in
/// every state rather than only in the default one.
public struct VitalsPalette: Equatable, Sendable {
    // Ground.
    public let background: Color
    public let panel: Color
    public let panelRaised: Color
    /// The surface a `Card` renders, resolved rather than blended at the point of use so the
    /// increased-contrast variant controls it and the contrast tests measure what ships.
    public let cardSurface: Color
    /// A `Card`'s outline. Quieter than the panel hairline in the default surface; identical
    /// to it when contrast is increased, where the hairline is structural.
    public let cardBorder: Color
    public let hairline: Color
    public let track: Color

    // Ink, brightest first.
    public let ink: Color
    public let ink2: Color
    public let ink3: Color
    public let ink4: Color

    // Semantic hues. Resolved through `Severity`, never used directly by a view.
    public let accent: Color
    public let positive: Color
    public let warning: Color
    public let critical: Color

    /// Whether this variant is the increased-contrast one, for the few places that also
    /// need to thicken a border rather than only brighten a colour.
    public let isHighContrast: Bool

    public init(tokens: Tokens, isHighContrast: Bool) {
        background = Color(hex: tokens.background)
        panel = Color(hex: tokens.panel)
        panelRaised = Color(hex: tokens.panelRaised)
        cardSurface = Color(hex: tokens.cardSurface)
        cardBorder = Color(hex: tokens.cardBorder)
        hairline = Color(hex: tokens.hairline)
        track = Color(hex: tokens.track)
        ink = Color(hex: tokens.ink)
        ink2 = Color(hex: tokens.ink2)
        ink3 = Color(hex: tokens.ink3)
        ink4 = Color(hex: tokens.ink4)
        accent = Color(hex: tokens.accent)
        positive = Color(hex: tokens.positive)
        warning = Color(hex: tokens.warning)
        critical = Color(hex: tokens.critical)
        self.isHighContrast = isHighContrast
    }

    /// The raw hex values, kept separately so the contrast tests can measure the real
    /// palette rather than a transcription of it that could drift.
    public struct Tokens: Sendable, Equatable {
        public let background: UInt32
        public let panel: UInt32
        public let panelRaised: UInt32
        public let cardSurface: UInt32
        public let cardBorder: UInt32
        public let hairline: UInt32
        public let track: UInt32
        public let ink: UInt32
        public let ink2: UInt32
        public let ink3: UInt32
        public let ink4: UInt32
        public let accent: UInt32
        public let positive: UInt32
        public let warning: UInt32
        public let critical: UInt32

        /// Every token that carries text, for a contrast sweep.
        public var inkTiers: [(name: String, value: UInt32)] {
            [("ink", ink), ("ink2", ink2), ("ink3", ink3), ("ink4", ink4)]
        }

        public var semanticHues: [(name: String, value: UInt32)] {
            [
                ("accent", accent), ("positive", positive),
                ("warning", warning), ("critical", critical),
            ]
        }

        /// Every surface text can sit on.
        public var surfaces: [(name: String, value: UInt32)] {
            [
                ("background", background), ("panel", panel),
                ("panelRaised", panelRaised), ("cardSurface", cardSurface),
            ]
        }
    }

    /// The default surface: dark industrial instrumentation, electric cyan on near-black.
    public static let standardTokens = Tokens(
        background: 0x06080A,
        panel: 0x0D1116,
        panelRaised: 0x141A21,
        cardSurface: 0x10151B,
        cardBorder: 0x1D252D,
        hairline: 0x232C35,
        track: 0x1B2129,
        ink: 0xF4F8FA,
        ink2: 0xC3D2DA,
        ink3: 0x93A6B1,
        ink4: 0x7A8C97,
        accent: 0x3FE0F0,
        positive: 0x46D9A6,
        warning: 0xF5B840,
        critical: 0xFF7A72
    )

    /// The Increase Contrast surface.
    ///
    /// Ink tiers are pulled up so even the faintest clears AAA, hues are brightened, and
    /// the hairline and track are raised enough to be structural rather than suggestive.
    /// The genre does not change - only the separation does.
    public static let highContrastTokens = Tokens(
        background: 0x000000,
        panel: 0x0B1015,
        panelRaised: 0x161D25,
        cardSurface: 0x10151C,
        cardBorder: 0x4A5A67,
        hairline: 0x4A5A67,
        track: 0x2C3540,
        ink: 0xFFFFFF,
        ink2: 0xE2ECF1,
        ink3: 0xC2D2DB,
        ink4: 0xAEC0CA,
        accent: 0x6FEAF7,
        positive: 0x74E6BC,
        warning: 0xFFC95C,
        critical: 0xFF9C95
    )

    public static let standard = VitalsPalette(tokens: standardTokens, isHighContrast: false)
    public static let highContrast = VitalsPalette(tokens: highContrastTokens, isHighContrast: true)

    public static func resolved(increasedContrast: Bool) -> VitalsPalette {
        increasedContrast ? .highContrast : .standard
    }

    /// Border width, thicker when contrast is increased so structure reads without relying
    /// on a subtle value difference.
    public var hairlineWidth: CGFloat { isHighContrast ? 1.5 : 1 }
}

private struct VitalsPaletteKey: EnvironmentKey {
    static let defaultValue = VitalsPalette.standard
}

extension EnvironmentValues {
    public var vitalsPalette: VitalsPalette {
        get { self[VitalsPaletteKey.self] }
        set { self[VitalsPaletteKey.self] = newValue }
    }
}

/// Resolves the palette from the system's contrast setting and publishes it to the
/// subtree. Applied once per window, at the root.
public struct VitalsPaletteProvider: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    /// Review override, read once at launch.
    ///
    /// Exists so the increased-contrast surface can be inspected without changing the
    /// machine's own accessibility settings. It only ever forces contrast *up*, so it cannot
    /// make the shipped default less readable than it already is.
    private static let forcedHighContrast =
        ProcessInfo.processInfo.environment["CV_FORCE_HIGH_CONTRAST"] == "1"

    public func body(content: Content) -> some View {
        content.environment(
            \.vitalsPalette,
            .resolved(increasedContrast: Self.forcedHighContrast || contrast == .increased)
        )
    }
}

extension View {
    /// Applies the resolved palette to this view and everything inside it.
    public func vitalsPalette() -> some View {
        modifier(VitalsPaletteProvider())
    }
}

// MARK: - Contrast measurement

/// WCAG relative luminance and contrast, so the palette is tested rather than eyeballed.
public enum Contrast {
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
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}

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
