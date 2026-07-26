import SwiftUI
import VitalsCore
import XCTest

@testable import VitalsUI

/// What a quota card is allowed to put on top of its own figures.
///
/// These render the real view offscreen and measure the pixels, because the defect this
/// pins is invisible to every value-level test: a card can resolve exactly the right
/// status, wording, and severity and still paint a dense diagonal hatch over the
/// percentages the reader opened the window for. The measurements below are deliberately
/// about *texture and legibility* rather than an exact image, so a legitimate change to
/// spacing or wording does not fail them.
final class QuotaCardRenderingTests: XCTestCase {

    // MARK: - Fixtures
    //
    // A fixed clock and fixed windows, so every state renders identically on every run.

    private static let now = Date(timeIntervalSince1970: 1_780_000_000)

    private static func codex(_ status: QuotaProviderStatus) -> ProviderQuota {
        ProviderQuota(
            provider: .codex,
            label: "Codex",
            source: "cli-rpc",
            plan: "prolite",
            windows: [
                QuotaWindow(
                    id: "codex-week",
                    label: "week",
                    kind: .weekly,
                    percentRemaining: 68,
                    percentUsed: 32,
                    resetsAt: now.addingTimeInterval(6 * 24 * 3600)
                ),
                QuotaWindow(
                    id: "codex-spark",
                    label: "GPT-5.3-Codex-Spark week",
                    kind: .model,
                    percentRemaining: 100,
                    percentUsed: 0,
                    resetsAt: now.addingTimeInterval(7 * 24 * 3600)
                ),
            ],
            credits: QuotaCredits(remaining: 0, isUnlimited: false, unit: "credits"),
            status: status,
            refreshedAt: now,
            message: nil
        )
    }

    /// Every state a card can reach, named so a failure says which one broke.
    private static let markedStates: [(name: String, status: QuotaProviderStatus, moduleIsStale: Bool)] = [
        ("provider stale", .stale, false),
        ("provider rate limited", .rateLimited, false),
        ("provider failed", .failed, false),
        ("module stale, provider fresh", .fresh, true),
    ]

    // MARK: - The measurements

    /// A dense repeating stripe texture is what "crisscross" looks like to a measurement:
    /// a bright run every few pixels, on essentially every row, including the rows that
    /// carry no content at all. Text and rails produce a handful of runs on the rows they
    /// occupy and none on the rows between them, so the *median* row separates the two
    /// cleanly without depending on how much text a card happens to have.
    private let maximumMedianBrightRunsPerRow = 4

    /// Ink is 0xF4F8FA. A card that dims or veils its figures loses this peak.
    private let minimumPeakLuminance = 0.80

    /// A card is mostly quiet surface. A wash, a veil, or a hatch over it is not.
    private let maximumBrightFraction = 0.08

    @MainActor
    func testAMarkedCardPaintsNoTextureOverItsFigures() throws {
        for (name, status, moduleIsStale) in Self.markedStates {
            let raster = try Self.renderCard(status: status, moduleIsStale: moduleIsStale)
            XCTAssertLessThanOrEqual(
                raster.medianBrightRunsPerRow, maximumMedianBrightRunsPerRow,
                "\(name): the card is painting a repeating texture over its own figures"
            )
        }
    }

    /// The other half of the same rule: a retained reading is still a reading, and it is
    /// the only number the reader has. Marking it must not veil or dim it.
    @MainActor
    func testAMarkedCardKeepsItsFiguresAtFullStrength() throws {
        let fresh = try Self.renderCard(status: .fresh, moduleIsStale: false)
        XCTAssertGreaterThan(fresh.peakLuminance, minimumPeakLuminance, "fresh card")

        for (name, status, moduleIsStale) in Self.markedStates {
            let raster = try Self.renderCard(status: status, moduleIsStale: moduleIsStale)
            XCTAssertGreaterThan(
                raster.peakLuminance, minimumPeakLuminance,
                "\(name): the figures have been dimmed or veiled"
            )
            XCTAssertLessThan(
                raster.brightFraction, maximumBrightFraction,
                "\(name): something light is covering the card"
            )
        }
    }

    /// The other direction: nothing over the figures still has to leave something to see.
    /// The rule is clipped to the card's own corner radius, so it is easy to clip away
    /// entirely and end up with a marking that only VoiceOver can find.
    @MainActor
    func testAMarkedCardDrawsItsMarkerRule() throws {
        let unmarked = try Self.renderCard(status: .fresh, moduleIsStale: false)
        for (name, status, moduleIsStale) in Self.markedStates {
            let marked = try Self.renderCard(status: status, moduleIsStale: moduleIsStale)
            XCTAssertGreaterThan(
                marked.leadingEdgeMeanLuminance, unmarked.leadingEdgeMeanLuminance * 2,
                "\(name): the marker rule is not reaching the card's leading edge"
            )
        }
    }

    /// Increased contrast raises every hue and hairline. The marking must stay restrained
    /// there too, rather than becoming the loudest thing on the card.
    @MainActor
    func testTheMarkingStaysRestrainedUnderIncreasedContrast() throws {
        let raster = try Self.renderCard(
            status: .stale, moduleIsStale: false, palette: .highContrast
        )
        XCTAssertLessThanOrEqual(
            raster.medianBrightRunsPerRow, maximumMedianBrightRunsPerRow,
            "increased contrast: the card is painting a repeating texture"
        )
        XCTAssertLessThan(raster.brightFraction, maximumBrightFraction, "increased contrast")
        try Self.writeFixtureIfRequested(raster, named: "increased contrast")
    }

    /// The whole column, in every state it can reach and at every width it is given, rather
    /// than the card alone: a module-level failure, a signed-out provider, and a missing
    /// tool each render a different branch, and any of them could acquire an obscuring
    /// treatment - or a marking that only fits at the widest column - later.
    @MainActor
    func testEveryQuotaColumnStateRendersItsFiguresLegiblyAtEveryWidth() throws {
        for state in QuotaColumnFixture.all {
            for width in QuotaColumnFixture.widths {
                let raster = try Self.raster(
                    of: state.column(width: width), width: width.column, palette: .standard
                )
                XCTAssertLessThanOrEqual(
                    raster.medianBrightRunsPerRow, maximumMedianBrightRunsPerRow,
                    "\(state.name) at \(width.name): a repeating texture is being painted"
                )
                XCTAssertLessThan(
                    raster.brightFraction, maximumBrightFraction,
                    "\(state.name) at \(width.name): something light is covering the column"
                )
                try Self.writeFixtureIfRequested(raster, named: "\(state.name) \(width.name)")
            }
        }
    }

    /// Marking a card must not reflow what is already on it.
    ///
    /// The badge is deliberately unsqueezable, so on a narrow column it took the width out
    /// of the provider's own name instead and broke it mid-word - "Co / dex", at a window
    /// width well above the compact threshold, and "Code / x" at the narrowest. Height does
    /// not catch that: the wrapped line fits inside the ring gauge's own height, and at
    /// compact widths it simply consumes the space the badge would have taken.
    ///
    /// Counting the bands of bright ink does catch it. A wrapped name is one more band than
    /// the same card unmarked, and the comparison is against that card rather than against a
    /// fixed number, so it stays true whatever the type or the fixture becomes.
    @MainActor
    func testMarkingACardDoesNotReflowTheTextAlreadyOnIt() throws {
        for width in QuotaColumnFixture.widths {
            // A stale *module* rather than a stale provider, so the only difference between
            // the two renders is the marking: a non-fresh provider would also add its own
            // line of explanation underneath.
            let unmarked = try Self.renderCard(
                status: .fresh, moduleIsStale: false, width: width
            )
            let marked = try Self.renderCard(
                status: .fresh, moduleIsStale: true, width: width
            )
            XCTAssertEqual(
                marked.brightRowBands, unmarked.brightRowBands,
                "at \(width.name): marking the card reflowed its text"
            )
        }
    }

    // MARK: - Rendering

    /// Where to drop the rendered states as PNGs, for a visual pass over all of them at
    /// once. Review tooling: unset, the assertions above still run and nothing is written.
    /// Mirrors `CV_FORCE_HIGH_CONTRAST`, which exists for the same reason.
    private static var fixtureDirectory: URL? {
        ProcessInfo.processInfo.environment["CV_QUOTA_FIXTURE_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    private static func writeFixtureIfRequested(_ raster: Raster, named name: String) throws {
        guard let directory = fixtureDirectory else { return }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let file = directory.appendingPathComponent(
            name.replacingOccurrences(of: " ", with: "-") + ".png"
        )
        try raster.pngData().write(to: file)
    }

    @MainActor
    private static func renderCard(
        status: QuotaProviderStatus,
        moduleIsStale: Bool,
        palette: VitalsPalette = .standard,
        width: QuotaColumnFixture.Width = .twoColumn(window: VitalsTheme.Layout.defaultWidth)
    ) throws -> Raster {
        let card = ProviderCard(
            provider: codex(status),
            now: now,
            isStale: moduleIsStale,
            isCompact: width.isCompact
        )
        // The card sits inside the panel's own padding.
        let available = width.column - VitalsTheme.Spacing.panelPadding * 2
        return try raster(of: card, width: available, palette: palette)
    }

    @MainActor
    private static func raster<Content: View>(
        of content: Content,
        width: CGFloat,
        palette: VitalsPalette
    ) throws -> Raster {
        let renderer = ImageRenderer(
            content: content
                .environment(\.vitalsPalette, palette)
                .frame(width: width)
                .background(palette.panel)
        )
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "offscreen rendering produced no image")
        return try Raster(image)
    }
}

/// Every state the quota column can reach, built from fixed values so each one renders
/// identically on every run and can be looked at without a provider, a network, or a
/// credential anywhere in the picture.
struct QuotaColumnFixture {
    let name: String
    let module: Module<QuotaSnapshot>
    let providers: [ProviderQuota]
    let hasEnabledProviders: Bool

    static let now = Date(timeIntervalSince1970: 1_780_000_000)

    /// A window width and the column width it produces.
    ///
    /// Both, because they are different questions: compactness follows the *window*, while
    /// the card is laid out in the *column*, and a marking that fits at 588 can still
    /// collide with the provider's own name at 340.
    struct Width {
        let window: CGFloat
        let column: CGFloat
        var isCompact: Bool { window < VitalsTheme.Layout.compactWidth }
        var name: String { "\(Int(window))" }

        /// The same arithmetic `DashboardView.columnWidths` performs - repeated here rather
        /// than called because that is main-actor isolated and this table is a constant.
        /// `DashboardLayoutTests` is what keeps the real split honest.
        static func twoColumn(window: CGFloat) -> Width {
            let content = window - VitalsTheme.Spacing.panel * 2
            let available = content - VitalsTheme.Spacing.panel
            return Width(
                window: window, column: available * VitalsTheme.Layout.quotaColumnFraction
            )
        }

        static func singleColumn(window: CGFloat) -> Width {
            Width(window: window, column: window - VitalsTheme.Spacing.panel * 2)
        }
    }

    /// The default width, the width the captain's window happens to be, the narrowest
    /// two-column window, and every single-column width down to the minimum.
    static let widths: [Width] = [
        .twoColumn(window: VitalsTheme.Layout.defaultWidth),
        .twoColumn(window: 879),
        .twoColumn(window: VitalsTheme.Layout.twoColumnMinimumWidth),
        .singleColumn(window: 700),
        .singleColumn(window: VitalsTheme.Layout.compactWidth),
        .singleColumn(window: VitalsTheme.Layout.windowMinimumWidth),
    ]

    func column(width: Width) -> QuotaColumn {
        QuotaColumn(
            module: module,
            providers: providers,
            hasEnabledProviders: hasEnabledProviders,
            now: Self.now,
            isCompact: width.isCompact
        )
    }

    private static func provider(
        _ status: QuotaProviderStatus,
        windows: Bool = true
    ) -> ProviderQuota {
        ProviderQuota(
            provider: .codex,
            label: "Codex",
            source: "cli-rpc",
            plan: "prolite",
            windows: windows
                ? [
                    QuotaWindow(
                        id: "codex-week",
                        label: "week",
                        kind: .weekly,
                        percentRemaining: 68,
                        percentUsed: 32,
                        resetsAt: now.addingTimeInterval(6 * 24 * 3600)
                    )
                ]
                : [],
            credits: windows ? QuotaCredits(remaining: 0, isUnlimited: false, unit: "credits") : nil,
            status: status,
            refreshedAt: now,
            message: nil
        )
    }

    private static func snapshot(_ status: ModuleStatus) -> Module<QuotaSnapshot> {
        Module(
            value: QuotaSnapshot(providers: [], schemaVersion: 2, generatedAt: now),
            sampledAt: now,
            status: status
        )
    }

    static let all: [QuotaColumnFixture] = [
        QuotaColumnFixture(
            name: "fresh",
            module: snapshot(.fresh),
            providers: [provider(.fresh)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "provider stale",
            module: snapshot(.fresh),
            providers: [provider(.stale)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "provider rate limited",
            module: snapshot(.fresh),
            providers: [provider(.rateLimited)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "provider failed",
            module: snapshot(.fresh),
            providers: [provider(.failed)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "provider signed out",
            module: snapshot(.fresh),
            providers: [provider(.authRequired)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "module stale retaining a reading",
            module: snapshot(.stale(.toolFailed)),
            providers: [provider(.fresh)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "module rate limited",
            module: snapshot(.rateLimited(retryAt: now.addingTimeInterval(300))),
            providers: [provider(.fresh)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "module signed out",
            module: Module(status: .signedOut),
            providers: [],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "module signed out retaining a reading",
            module: snapshot(.signedOut),
            providers: [provider(.fresh)],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "tool missing",
            module: Module(status: .unavailable(.toolMissing)),
            providers: [],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "no providers enabled",
            module: Module(status: .loading),
            providers: [],
            hasEnabledProviders: false
        ),
        QuotaColumnFixture(
            name: "no reading yet",
            module: Module(status: .loading),
            providers: [],
            hasEnabledProviders: true
        ),
        QuotaColumnFixture(
            name: "no windows returned",
            module: snapshot(.fresh),
            providers: [],
            hasEnabledProviders: true
        ),
    ]
}

/// A rendered view, reduced to luminance so the assertions read as perception rather than
/// as colour arithmetic.
private struct Raster {
    let width: Int
    let height: Int
    /// Row-major, 0-1.
    let luminance: [Double]
    private let image: CGImage

    init(_ image: CGImage) throws {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        // The buffer is handed over inside `withUnsafeMutableBytes` rather than as `&pixels`:
        // an inout-to-pointer conversion is only valid for the call it is written in, so a
        // context built that way would draw into a pointer that is already dangling. It would
        // not crash - it would leave every luminance zero, and a measurement of nothing
        // compares equal to a measurement of nothing.
        try pixels.withUnsafeMutableBytes { buffer in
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
        self.image = image
        self.width = width
        self.height = height
        luminance = stride(from: 0, to: pixels.count, by: 4).map { (index: Int) -> Double in
            let red: Double = Double(pixels[index]) / 255
            let green: Double = Double(pixels[index + 1]) / 255
            let blue: Double = Double(pixels[index + 2]) / 255
            return 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
    }

    /// Above this a pixel reads as ink or as a light mark rather than as surface.
    private static let brightThreshold = 0.45

    var brightFraction: Double {
        guard !luminance.isEmpty else { return 0 }
        return Double(luminance.count { $0 > Self.brightThreshold }) / Double(luminance.count)
    }

    var peakLuminance: Double { luminance.max() ?? 0 }

    /// Only the brightest ink clears this: the card's headline figures and the provider's
    /// own name. Supporting text, rails, the gauge, and the amber marking all sit below it,
    /// so a band count is a count of lines of primary text.
    private static let inkThreshold = 0.75

    /// Bands of consecutive rows carrying primary ink, which is one per line of it.
    var brightRowBands: Int {
        guard width > 0, height > 0 else { return 0 }
        var bands = 0
        var wasInk = false
        for row in 0..<height {
            let isInk = (0..<width).contains {
                luminance[row * width + $0] > Self.inkThreshold
            }
            if isInk, !wasInk { bands += 1 }
            wasInk = isInk
        }
        return bands
    }

    /// The strip the marker rule occupies, in rendered pixels rather than points.
    private static var leadingEdgeColumns: Int { Int(VitalsTheme.Layout.markerRuleWidth * 2) }

    /// Mean luminance down the leading edge, which is the only place the marker rule is
    /// drawn - so an absent rule reads here as surface.
    var leadingEdgeMeanLuminance: Double {
        let columns = min(Self.leadingEdgeColumns, width)
        guard columns > 0, height > 0 else { return 0 }
        var total = 0.0
        for row in 0..<height {
            for column in 0..<columns {
                total += luminance[row * width + column]
            }
        }
        return total / Double(height * columns)
    }

    /// Runs of consecutive bright pixels per row, which is what a stripe pattern inflates.
    var medianBrightRunsPerRow: Int {
        guard width > 0, height > 0 else { return 0 }
        var counts: [Int] = []
        counts.reserveCapacity(height)
        for row in 0..<height {
            var runs = 0
            var wasBright = false
            for column in 0..<width {
                let isBright = luminance[row * width + column] > Self.brightThreshold
                if isBright, !wasBright { runs += 1 }
                wasBright = isBright
            }
            counts.append(runs)
        }
        counts.sort()
        return counts[counts.count / 2]
    }

    func pngData() throws -> Data {
        let representation = NSBitmapImageRep(cgImage: image)
        return try XCTUnwrap(
            representation.representation(using: .png, properties: [:]),
            "could not encode the rendered state as PNG"
        )
    }
}
