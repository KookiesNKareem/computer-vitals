import XCTest

@testable import VitalsUI

/// The palette, measured.
///
/// The revised design brief called for a high-luminance text hierarchy meeting at
/// least WCAG AA. These tests compute the real contrast ratio for every text tier
/// against every surface it can sit on, so a token cannot be darkened later without
/// failing the build.
final class VitalsThemeTests: XCTestCase {
    /// WCAG AA for normal-size text.
    private let aa = 4.5
    /// WCAG AAA for normal-size text, which the primary tiers are held to.
    private let aaa = 7.0

    func testEveryInkTierClearsAAOnEverySurface() {
        for surface in Contrast.Token.surfaces {
            for tier in Contrast.Token.inkTiers {
                let ratio = Contrast.ratio(tier.value, on: surface.value)
                XCTAssertGreaterThanOrEqual(
                    ratio, aa,
                    "\(tier.name) on \(surface.name) is \(String(format: "%.2f", ratio)):1, below AA"
                )
            }
        }
    }

    /// The two tiers that carry body text and secondary prose are held to AAA, not just
    /// AA - the faint-text failure this palette was revised to fix lived here.
    func testPrimaryAndSecondaryInkClearAAA() {
        for surface in Contrast.Token.surfaces {
            for tier in [("ink", Contrast.Token.ink), ("ink2", Contrast.Token.ink2)] {
                let ratio = Contrast.ratio(tier.1, on: surface.value)
                XCTAssertGreaterThanOrEqual(
                    ratio, aaa,
                    "\(tier.0) on \(surface.name) is \(String(format: "%.2f", ratio)):1, below AAA"
                )
            }
        }
    }

    func testPrimaryInkIsGenuinelyHighLuminance() {
        let ratio = Contrast.ratio(Contrast.Token.ink, on: Contrast.Token.background)
        XCTAssertGreaterThan(
            ratio, 17,
            "primary ink measured \(String(format: "%.2f", ratio)):1; the brief calls for a bright top tier"
        )
    }

    /// The faintest tier is the one that previously failed. It is still the faintest,
    /// but it is now comfortably readable.
    func testFaintestTierIsStillComfortablyReadable() {
        let ratio = Contrast.ratio(Contrast.Token.ink4, on: Contrast.Token.background)
        XCTAssertGreaterThan(ratio, 5.0, "faintest tier measured \(String(format: "%.2f", ratio)):1")
    }

    func testStatusHuesClearAAOnEverySurface() {
        for surface in Contrast.Token.surfaces {
            for hue in Contrast.Token.statusHues {
                let ratio = Contrast.ratio(hue.value, on: surface.value)
                XCTAssertGreaterThanOrEqual(
                    ratio, aa,
                    "\(hue.name) on \(surface.name) is \(String(format: "%.2f", ratio)):1, below AA"
                )
            }
        }
    }

    /// The tiers must be a genuine hierarchy: each step measurably quieter than the one
    /// above, or the hierarchy is decorative.
    func testInkTiersDescendMonotonically() {
        let ratios = Contrast.Token.inkTiers.map {
            Contrast.ratio($0.value, on: Contrast.Token.background)
        }
        for index in 1..<ratios.count {
            XCTAssertLessThan(
                ratios[index], ratios[index - 1],
                "tier \(index) must be quieter than tier \(index - 1)"
            )
        }
    }

    /// Sanity check on the contrast maths itself, against known values.
    func testContrastArithmeticMatchesKnownValues() {
        XCTAssertEqual(Contrast.ratio(0xFFFFFF, on: 0x000000), 21, accuracy: 0.01)
        XCTAssertEqual(Contrast.ratio(0x000000, on: 0x000000), 1, accuracy: 0.001)
        // Ratio is symmetric.
        XCTAssertEqual(
            Contrast.ratio(0xFFFFFF, on: 0x767676),
            Contrast.ratio(0x767676, on: 0xFFFFFF),
            accuracy: 0.001
        )
    }

    // MARK: - Colour is never the only carrier

    func testRemainingColourBandsAreDistinctAndOrdered() {
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 5), VitalsTheme.critical)
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 10), VitalsTheme.critical)
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 11), VitalsTheme.warn)
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 25), VitalsTheme.warn)
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 26), VitalsTheme.brand)
        XCTAssertEqual(VitalsTheme.remainingColor(percent: 100), VitalsTheme.brand)
    }

    func testUsageColourBandsAreDistinctAndOrdered() {
        XCTAssertEqual(VitalsTheme.usageColor(fraction: 0.10), VitalsTheme.brand)
        XCTAssertEqual(VitalsTheme.usageColor(fraction: 0.80), VitalsTheme.warn)
        XCTAssertEqual(VitalsTheme.usageColor(fraction: 0.95), VitalsTheme.critical)
    }
}
