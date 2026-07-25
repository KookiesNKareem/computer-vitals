import XCTest

@testable import VitalsUI

/// The palette, measured, in both contrast variants.
///
/// The brief calls for a high-luminance text hierarchy meeting at least WCAG AA in every
/// state. These tests compute the real contrast ratio for every text tier against every
/// surface it can sit on, in both the default and the increased-contrast surface, so a
/// token cannot be darkened later without failing the build.
final class VitalsThemeTests: XCTestCase {
    /// WCAG AA for normal-size text.
    private let aa = 4.5
    /// WCAG AAA for normal-size text.
    private let aaa = 7.0

    private var variants: [(name: String, tokens: VitalsPalette.Tokens)] {
        [
            ("standard", VitalsPalette.standardTokens),
            ("increased contrast", VitalsPalette.highContrastTokens),
        ]
    }

    func testEveryInkTierClearsAAOnEverySurfaceInEveryVariant() {
        for variant in variants {
            for surface in variant.tokens.surfaces {
                for tier in variant.tokens.inkTiers {
                    let ratio = Contrast.ratio(tier.value, on: surface.value)
                    XCTAssertGreaterThanOrEqual(
                        ratio, aa,
                        "\(variant.name): \(tier.name) on \(surface.name) is "
                            + "\(String(format: "%.2f", ratio)):1, below AA"
                    )
                }
            }
        }
    }

    /// The two tiers carrying body text and secondary prose are held to AAA - the faint-text
    /// failure this palette was revised to fix lived here.
    func testPrimaryAndSecondaryInkClearAAA() {
        for variant in variants {
            for surface in variant.tokens.surfaces {
                for tier in [("ink", variant.tokens.ink), ("ink2", variant.tokens.ink2)] {
                    let ratio = Contrast.ratio(tier.1, on: surface.value)
                    XCTAssertGreaterThanOrEqual(
                        ratio, aaa,
                        "\(variant.name): \(tier.0) on \(surface.name) is "
                            + "\(String(format: "%.2f", ratio)):1, below AAA"
                    )
                }
            }
        }
    }

    func testPrimaryInkIsGenuinelyHighLuminance() {
        for variant in variants {
            let ratio = Contrast.ratio(variant.tokens.ink, on: variant.tokens.background)
            XCTAssertGreaterThan(
                ratio, 17,
                "\(variant.name): primary ink measured \(String(format: "%.2f", ratio)):1"
            )
        }
    }

    /// The faintest tier is the one that previously failed outright. It is still the
    /// faintest, and it is now comfortably readable.
    func testFaintestTierIsComfortablyReadable() {
        XCTAssertGreaterThan(
            Contrast.ratio(VitalsPalette.standardTokens.ink4, on: VitalsPalette.standardTokens.background),
            5.0
        )
    }

    /// Increased contrast must actually increase it, tier for tier - otherwise honouring the
    /// setting is cosmetic.
    func testIncreasedContrastRaisesEveryTier() {
        let standard = VitalsPalette.standardTokens
        let increased = VitalsPalette.highContrastTokens
        for (index, tier) in standard.inkTiers.enumerated() {
            let before = Contrast.ratio(tier.value, on: standard.background)
            let after = Contrast.ratio(increased.inkTiers[index].value, on: increased.background)
            XCTAssertGreaterThan(after, before, "\(tier.name) must be higher contrast, not merely different")
        }
        // And the faintest tier clears AAA in that variant, not merely AA.
        XCTAssertGreaterThanOrEqual(
            Contrast.ratio(increased.ink4, on: increased.background), aaa
        )
    }

    func testSemanticHuesClearAAOnEverySurfaceInEveryVariant() {
        for variant in variants {
            for surface in variant.tokens.surfaces {
                for hue in variant.tokens.semanticHues {
                    let ratio = Contrast.ratio(hue.value, on: surface.value)
                    XCTAssertGreaterThanOrEqual(
                        ratio, aa,
                        "\(variant.name): \(hue.name) on \(surface.name) is "
                            + "\(String(format: "%.2f", ratio)):1, below AA"
                    )
                }
            }
        }
    }

    /// The primary button puts dark ink on the accent fill. That pair has to clear AA too,
    /// and it is the one place in the product where the accent is a background.
    func testPrimaryButtonInkOnAccentClearsAA() {
        for variant in variants {
            let ratio = Contrast.ratio(variant.tokens.background, on: variant.tokens.accent)
            XCTAssertGreaterThanOrEqual(
                ratio, aa,
                "\(variant.name): primary button ink on accent is \(String(format: "%.2f", ratio)):1"
            )
        }
    }

    /// The tiers must be a genuine hierarchy: each measurably quieter than the one above, or
    /// the hierarchy is decorative.
    func testInkTiersDescendMonotonically() {
        for variant in variants {
            let ratios = variant.tokens.inkTiers.map {
                Contrast.ratio($0.value, on: variant.tokens.background)
            }
            for index in 1..<ratios.count {
                XCTAssertLessThan(
                    ratios[index], ratios[index - 1],
                    "\(variant.name): tier \(index) must be quieter than tier \(index - 1)"
                )
            }
        }
    }

    /// A card renders its own surface, and the sweep above covers it because it is a token
    /// rather than an opacity applied at the point of use. This pins the relationship the
    /// surface expresses: a card is a quiet inset within its panel, not a raised slab.
    func testTheCardSurfaceIsAResolvedTokenInsetWithinItsPanel() {
        for variant in variants {
            XCTAssertTrue(
                variant.tokens.surfaces.contains { $0.name == "cardSurface" },
                "\(variant.name): the surface cards render must be measured for contrast"
            )
            let card = Contrast.relativeLuminance(variant.tokens.cardSurface)
            XCTAssertLessThan(
                card, Contrast.relativeLuminance(variant.tokens.panelRaised),
                "\(variant.name): a card must be quieter than the raised surface"
            )
            XCTAssertGreaterThan(
                card, Contrast.relativeLuminance(variant.tokens.background),
                "\(variant.name): a card must still separate from the window ground"
            )
        }
    }

    /// The card outline is quieter than the panel hairline by default, but increased contrast
    /// deliberately makes the hairline structural - so the card border must not walk that back.
    func testIncreasedContrastDoesNotWeakenTheCardBorder() {
        let standard = VitalsPalette.standardTokens
        let increased = VitalsPalette.highContrastTokens
        XCTAssertEqual(
            increased.cardBorder, increased.hairline,
            "the increased-contrast card border must be the full structural hairline"
        )
        XCTAssertGreaterThan(
            Contrast.ratio(increased.cardBorder, on: increased.cardSurface),
            Contrast.ratio(standard.cardBorder, on: standard.cardSurface),
            "the card outline must separate more, not less, when contrast is increased"
        )
        XCTAssertGreaterThan(
            Contrast.relativeLuminance(standard.cardBorder),
            Contrast.relativeLuminance(standard.cardSurface),
            "the default card outline must still be visible against its own surface"
        )
    }

    /// Structure must not depend on a subtle value difference when contrast is increased.
    func testIncreasedContrastThickensBorders() {
        XCTAssertGreaterThan(VitalsPalette.highContrast.hairlineWidth, VitalsPalette.standard.hairlineWidth)
        XCTAssertTrue(VitalsPalette.highContrast.isHighContrast)
        XCTAssertFalse(VitalsPalette.standard.isHighContrast)
    }

    func testPaletteResolvesFromTheContrastSetting() {
        XCTAssertEqual(VitalsPalette.resolved(increasedContrast: false), .standard)
        XCTAssertEqual(VitalsPalette.resolved(increasedContrast: true), .highContrast)
    }

    /// Sanity check on the contrast maths itself, against known values.
    func testContrastArithmeticMatchesKnownValues() {
        XCTAssertEqual(Contrast.ratio(0xFFFFFF, on: 0x000000), 21, accuracy: 0.01)
        XCTAssertEqual(Contrast.ratio(0x000000, on: 0x000000), 1, accuracy: 0.001)
        XCTAssertEqual(
            Contrast.ratio(0xFFFFFF, on: 0x767676),
            Contrast.ratio(0x767676, on: 0xFFFFFF),
            accuracy: 0.001
        )
    }
}
