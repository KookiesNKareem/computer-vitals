import SwiftUI
import VitalsCore

// Shared building blocks.
//
// A rule runs through all of them: a healthy reading carries no label. Status is stated
// once at the top of the window, and only the exceptional reading earns a hue, a shape,
// and a word. That is why there is no "status chip" component here at all.

/// A titled panel. The one container in the product.
struct Panel<Content: View>: View {
    let title: String
    /// Optional trailing content: a segmented control, a count, an action.
    var accessory: AnyView?
    /// What VoiceOver announces on entering, when the title alone does not carry the
    /// container's state. A value would not do: this element already declares
    /// `.accessibilityElement(children: .contain)`, and a container's state has to travel
    /// in its label to be announced reliably.
    var spokenLabel: String?
    @ViewBuilder var content: Content

    @Environment(\.vitalsPalette) private var palette

    init(
        title: String,
        accessory: AnyView? = nil,
        spokenLabel: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.accessory = accessory
        self.spokenLabel = spokenLabel
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
            HStack(alignment: .center, spacing: VitalsTheme.Spacing.tight) {
                Text(title.uppercased())
                    .font(VitalsTheme.label())
                    .tracking(VitalsTheme.Tracking.panelTitle)
                    .foregroundStyle(palette.ink3)
                Spacer(minLength: VitalsTheme.Spacing.tight)
                if let accessory { accessory }
            }
            // Reserves the control height even when the accessory is text, so panel titles
            // sit on the same baseline across the window.
            .frame(minHeight: ControlMetrics.minimumHitHeight)
            content
        }
        .padding(VitalsTheme.Spacing.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner))
        .overlay(
            RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner)
                .strokeBorder(palette.hairline, lineWidth: palette.hairlineWidth)
        )
        // A labelled container, so VoiceOver announces what it is entering.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spokenLabel ?? title)
    }
}

/// A card inside a panel.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        content
            .padding(VitalsTheme.Spacing.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.cardSurface,
                in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.cardCorner)
            )
            .overlay(
                RoundedRectangle(cornerRadius: VitalsTheme.Layout.cardCorner)
                    .strokeBorder(palette.cardBorder, lineWidth: palette.hairlineWidth)
            )
    }
}

/// A micro-label: uppercase, tracked, monospaced.
struct MicroLabel: View {
    let text: String
    var tier: InkTier = .tertiary

    @Environment(\.vitalsPalette) private var palette

    enum InkTier {
        case secondary
        case tertiary
    }

    var body: some View {
        Text(text.uppercased())
            .font(VitalsTheme.label())
            .tracking(VitalsTheme.Tracking.label)
            .foregroundStyle(tier == .secondary ? palette.ink2 : palette.ink3)
    }
}

/// A horizontal rail with a filled portion.
///
/// Decorative: the readable value always sits beside it, so the bar never has to be
/// interpreted. A bar with no number is a leaderboard, not a diagnostic.
struct MetricRail: View {
    /// 0-1. Nil renders an empty track, which is how a metric with no value yet appears.
    let fraction: Double?
    let severity: Severity

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.track)
                if let fraction {
                    Capsule()
                        .fill(severity.fillColor(palette: palette))
                        .frame(width: max(0, min(1, fraction)) * geometry.size.width)
                }
            }
        }
        .frame(height: VitalsTheme.Layout.railHeight)
        .accessibilityHidden(true)
    }
}

/// The ring gauge used for a provider's headline window.
struct RingGauge: View {
    let fraction: Double
    let severity: Severity
    var diameter: CGFloat = VitalsTheme.Layout.gaugeDiameter

    @Environment(\.vitalsPalette) private var palette
    /// Animation is suppressed entirely when the system asks for reduced motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = max(0, min(1, fraction))
        ZStack {
            Circle()
                .strokeBorder(palette.track, lineWidth: VitalsTheme.Layout.gaugeLineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(
                    severity.fillColor(palette: palette),
                    style: StrokeStyle(lineWidth: VitalsTheme.Layout.gaugeLineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: clamped)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// What a reading the app cannot stand behind as current is called, in one place.
///
/// A pure value so the words are pinned by a test rather than typed into a view body, and
/// so the badge on screen and the phrase VoiceOver speaks can never drift apart.
enum NotCurrentMark {
    /// The shape, so the state is not carried by hue alone.
    static let symbolName = "clock.badge.exclamationmark"
    /// The words, so it is not carried by shape and hue alone either.
    static let label = "not current"
    /// What the enclosing element's accessibility label appends.
    static let spoken = "reading is not current"
}

/// Names a retained reading in words, beside the figures it applies to.
///
/// Deliberately silent to VoiceOver: the enclosing card or panel speaks
/// `NotCurrentMark.spoken` as part of its own label, and a badge that also announced
/// itself would say the same thing twice.
struct NotCurrentBadge: View {
    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(spacing: ControlMetrics.iconLabelGap) {
            Image(systemName: NotCurrentMark.symbolName)
                .font(.system(size: VitalsTheme.FontSize.caption, weight: .medium))
            Text(NotCurrentMark.label.uppercased())
                .font(VitalsTheme.label(VitalsTheme.FontSize.caption))
                .tracking(VitalsTheme.Tracking.label)
        }
        .foregroundStyle(palette.warning)
        // Never truncated or wrapped: the marking is the point, and a half-drawn one is
        // worse than none. The provider's own label yields the width instead.
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// Marks the figures the app cannot stand behind as current.
///
/// One thin rule down the leading edge, and nothing at all on top of the numbers. An
/// earlier version drew a diagonal hatch over the whole card and dimmed it to 60%, which
/// made a perfectly good retained reading unreadable - the reader opened the window for
/// those percentages, and a retained one is the only figure they have. Texture is not a
/// statement in any case: the words come from `NotCurrentBadge` and from the quiet line
/// under the figures, and the accessibility label speaks them.
struct NotCurrentMarking: ViewModifier {
    let marks: Bool
    /// The radius of the surface being marked, so the rule follows its corners instead of
    /// squaring them off. No default: a call site that guessed zero here would square off
    /// its own rounded background.
    let cornerRadius: CGFloat

    @Environment(\.vitalsPalette) private var palette

    func body(content: Content) -> some View {
        content
            .overlay {
                if marks {
                    // The clip is on the rule, not on the content: it exists only to round
                    // the rule's own ends, and nothing here should reshape what it marks.
                    Rectangle()
                        .fill(palette.warning)
                        .frame(width: VitalsTheme.Layout.markerRuleWidth)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension View {
    /// - Parameter cornerRadius: the radius of the surface underneath, so the marker rule
    ///   is clipped to it rather than overhanging a rounded corner.
    func marksReadingNotCurrent(_ marks: Bool, cornerRadius: CGFloat) -> some View {
        modifier(NotCurrentMarking(marks: marks, cornerRadius: cornerRadius))
    }
}

/// A quiet one-line note: the only treatment a degraded or absent reading gets.
///
/// There is deliberately no banner and no warning surface anywhere in this product. A
/// permanent warning trains the reader to ignore warnings, and a signed-out provider is
/// not a fault.
struct QuietNote: View {
    let text: String
    var severity: Severity = .calm
    /// Overrides the severity's own symbol, for the cases where a more specific one reads
    /// better - a missing tool is informational, not an alert.
    var symbolOverride: String?

    @Environment(\.vitalsPalette) private var palette
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let style = severity.style(
            palette: palette, differentiateWithoutColor: differentiateWithoutColor
        )
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.iconLabelGap) {
            if let symbol = symbolOverride ?? (style.showsSymbol ? style.symbolName : nil) {
                Image(systemName: symbol)
                    .font(.system(size: VitalsTheme.FontSize.caption, weight: .medium))
                    .foregroundStyle(severity == .calm ? palette.ink3 : style.tint)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(VitalsTheme.text(VitalsTheme.FontSize.body))
                .foregroundStyle(severity == .calm ? palette.ink3 : style.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A measured value, with the unit set one step smaller beside it.
///
/// Unit placement in one component, so "%" and "GB" and "credits" all sit the same
/// distance from their number everywhere in the product.
struct ValueWithUnit: View {
    let value: String
    let unit: String?
    var size: CGFloat = VitalsTheme.FontSize.rowValue
    var severity: Severity = .calm
    var weight: Font.Weight = .medium

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value)
                .font(VitalsTheme.number(size, weight: weight))
                .foregroundStyle(severity.style(palette: palette).tint)
            if let unit {
                Text(unit)
                    .font(VitalsTheme.label(max(8, size * 0.55)))
                    .foregroundStyle(palette.ink4)
            }
        }
        // Tabular figures, so a value that changes width does not shift its neighbours.
        .monospacedDigit()
    }
}

/// Footprint movement, shown as a glyph and named in the accessibility label.
struct GrowthGlyph: View {
    let growth: GrowthMarker

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        let severity = Severity.growth(growth)
        Group {
            switch growth {
            case .growing:
                Image(systemName: "arrow.up")
                    .foregroundStyle(severity.style(palette: palette).tint)
            case .shrinking:
                Image(systemName: "arrow.down").foregroundStyle(palette.ink4)
            case .steady:
                // A healthy reading needs no marker beyond a neutral dash.
                Text("–").foregroundStyle(palette.ink4)
            }
        }
        .font(.system(size: 9, weight: .bold))
        .accessibilityLabel(growth.accessibilityDescription)
    }
}

/// A severity badge: hue, shape, and word together.
///
/// Used by the assessment banner and the disk alert. Never used for a calm reading, which
/// is what keeps the dashboard from becoming a field of chips.
struct SeverityBadge: View {
    let severity: Severity
    let text: String

    @Environment(\.vitalsPalette) private var palette
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let style = severity.style(palette: palette, differentiateWithoutColor: differentiateWithoutColor)
        HStack(spacing: ControlMetrics.iconLabelGap) {
            if let symbol = style.symbolName, style.showsSymbol {
                Image(systemName: symbol)
                    .font(.system(size: VitalsTheme.FontSize.caption, weight: .medium))
                    .accessibilityHidden(true)
            }
            Text(text.uppercased())
                .font(VitalsTheme.label(VitalsTheme.FontSize.caption))
                .tracking(VitalsTheme.Tracking.label)
        }
        .foregroundStyle(style.tint)
    }
}
