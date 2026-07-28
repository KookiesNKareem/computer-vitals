import SwiftUI
import VitalsCore
import XCTest

@testable import VitalsUI

/// The header readout, rendered to pixels.
///
/// A `Canvas` ignoring `foregroundStyle` has already shipped one marking that looked
/// nothing like its intent, so the rule in this project is to render the view and measure
/// it rather than to read the code and believe it. What is measured here is the contract a
/// paused dashboard depends on: a reading that is no longer current is *marked*, and the
/// figures beside it are never dimmed or painted over to say so.
@MainActor
final class FreshnessReadoutRenderingTests: XCTestCase {

    private let current = Freshness(
        systemAge: 1, quotaAge: 30, systemStale: false, quotaStale: false
    )
    private let paused = Freshness(
        systemAge: 1800, quotaAge: 1800, systemStale: false, quotaStale: false
    )

    /// The paused readout must carry warm, warning-tinted ink that the current one does
    /// not. This is the existing not-current treatment, reached by age alone.
    func testAPausedReadoutIsMarkedInTheWarningTint() throws {
        let currentPixels = try render(current)
        let pausedPixels = try render(paused)

        XCTAssertEqual(
            currentPixels.warmFraction, 0, accuracy: 0.002,
            "a current reading is quiet grey, with nothing to alarm about"
        )
        XCTAssertGreaterThan(
            pausedPixels.warmFraction, 0.01,
            "a reading that is no longer current is marked in the warning tint"
        )
    }

    /// Marked, never veiled. The paused readout adds a symbol and a warmer tint; it must
    /// not dim or cover what it is describing, so its ink coverage may only go up.
    func testTheMarkingAddsInkRatherThanTakingItAway() throws {
        let currentPixels = try render(current)
        let pausedPixels = try render(paused)

        XCTAssertGreaterThan(
            pausedPixels.inkFraction, currentPixels.inkFraction,
            "the marking is an addition - the clock symbol and a longer age - never a veil"
        )
        XCTAssertGreaterThan(
            pausedPixels.inkFraction, 0.02,
            "and the line is genuinely legible rather than washed out"
        )
    }

    /// The words themselves have to change too, or the marking is decoration.
    func testTheReadoutNamesTheRealAge() {
        XCTAssertEqual(current.summary, "Updated 1s ago · quota 30s ago")
        XCTAssertEqual(paused.summary, "Updated 30m ago · quota 30m ago")
    }

    // MARK: - Rendering

    private struct Pixels {
        /// Fraction of pixels appreciably brighter than the surface: the ink on the line.
        let inkFraction: Double
        /// Fraction of pixels that are distinctly warm - red well above blue - which is
        /// what the warning tint looks like and what quiet grey never is.
        let warmFraction: Double
    }

    private func render(_ freshness: Freshness) throws -> Pixels {
        let palette = VitalsPalette.standard
        let view = FreshnessReadout(freshness: freshness, isCompact: false)
            .environment(\.vitalsPalette, palette)
            .padding(4)
            .background(palette.background)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "offscreen rendering produced no image")

        let width = image.width
        let height = image.height
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        try raw.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ),
                "could not build a bitmap context"
            )
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var ink = 0
        var warm = 0
        let total = width * height
        for index in stride(from: 0, to: raw.count, by: 4) {
            let red = Double(raw[index]) / 255
            let green = Double(raw[index + 1]) / 255
            let blue = Double(raw[index + 2]) / 255
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            if luminance > 0.30 { ink += 1 }
            // Amber is red-dominant with blue well behind it. Grey ink, however bright,
            // has its three channels within a hair of each other.
            if red - blue > 0.20, red > green, luminance > 0.20 { warm += 1 }
        }
        return Pixels(
            inkFraction: Double(ink) / Double(total),
            warmFraction: Double(warm) / Double(total)
        )
    }
}
