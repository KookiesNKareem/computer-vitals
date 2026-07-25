import SwiftUI
import VitalsCore

// Shared building blocks for both windows.
//
// A rule runs through all of them: a healthy reading carries no label. Status is stated
// once at the top of the window, and only the exceptional reading earns colour or a
// word. That is why there is no "status chip" component here at all.

/// A titled panel. The one container in the product.
struct Panel<Content: View>: View {
    let title: String
    /// Optional trailing content: a segmented control, a count, a link.
    var accessory: AnyView?
    @ViewBuilder var content: Content

    init(title: String, accessory: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title.uppercased())
                    .font(VitalsTheme.label())
                    .tracking(1.4)
                    .foregroundStyle(VitalsTheme.ink3)
                Spacer(minLength: 8)
                if let accessory { accessory }
            }
            content
        }
        .padding(VitalsTheme.Layout.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VitalsTheme.panel, in: RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner))
        .overlay(
            RoundedRectangle(cornerRadius: VitalsTheme.Layout.panelCorner)
                .strokeBorder(VitalsTheme.hairline, lineWidth: 1)
        )
        // The panel is a labelled container so VoiceOver announces what it is entering.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A micro-label: uppercase, tracked, monospaced.
struct MicroLabel: View {
    let text: String
    var color: Color = VitalsTheme.ink3

    var body: some View {
        Text(text.uppercased())
            .font(VitalsTheme.label())
            .tracking(1.2)
            .foregroundStyle(color)
    }
}

/// A horizontal rail with a filled portion. The workhorse metric shape.
///
/// Decorative: the readable value always sits beside it, so the bar never has to be
/// interpreted. That was a real defect in the design review - a bar with no number is a
/// leaderboard, not a diagnostic.
struct MetricRail: View {
    /// 0-1.
    let fraction: Double
    let color: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(VitalsTheme.track)
                Capsule()
                    .fill(color)
                    .frame(width: max(0, min(1, fraction)) * geometry.size.width)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The ring gauge used for a provider's headline window.
struct RingGauge: View {
    let fraction: Double
    let color: Color
    var lineWidth: CGFloat = 5
    var diameter: CGFloat = 68

    /// Animation is suppressed when the system asks for reduced motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = max(0, min(1, fraction))
        ZStack {
            Circle()
                .strokeBorder(VitalsTheme.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: clamped)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// Marks a value the app cannot stand behind as current.
///
/// A diagonal hatch plus dimming, so staleness is never conveyed by opacity alone -
/// opacity is not perceivable as a state, and colour alone is not acceptable either.
struct StaleOverlay: ViewModifier {
    let isStale: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isStale ? 0.55 : 1)
            .overlay {
                if isStale {
                    HatchPattern()
                        .foregroundStyle(VitalsTheme.warn.opacity(0.16))
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func staleValue(_ isStale: Bool) -> some View {
        modifier(StaleOverlay(isStale: isStale))
    }
}

/// Diagonal hatching, drawn rather than imaged so it scales with the window.
private struct HatchPattern: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 6
            var path = Path()
            var offset: CGFloat = -size.height
            while offset < size.width {
                path.move(to: CGPoint(x: offset, y: size.height))
                path.addLine(to: CGPoint(x: offset + size.height, y: 0))
                offset += spacing
            }
            context.stroke(path, with: .color(.white), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// A quiet one-line note: the only treatment a degraded provider gets.
///
/// There is deliberately no banner and no warning surface. A permanent warning trains
/// the reader to ignore warnings, and a provider being signed out is not a fault.
struct QuietNote: View {
    let text: String
    var color: Color = VitalsTheme.ink3
    /// A shape as well as a hue, so the note does not depend on colour to read as
    /// exceptional.
    var symbol: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(VitalsTheme.text(11))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A large monospaced percentage with a small trailing unit.
struct BigPercent: View {
    let percent: Int
    let color: Color
    var size: CGFloat = 26
    var unit: String = "%"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("\(percent)")
                .font(VitalsTheme.number(size, weight: .semibold))
                .foregroundStyle(color)
            Text(unit)
                .font(VitalsTheme.number(size * 0.5, weight: .medium))
                .foregroundStyle(color.opacity(0.85))
        }
        // Digits must not reflow as the value changes.
        .monospacedDigit()
    }
}

/// Growth, shown as a glyph *and* named in the accessibility label.
struct GrowthGlyph: View {
    let growth: GrowthMarker

    var body: some View {
        Group {
            switch growth {
            case .growing:
                Image(systemName: "arrow.up").foregroundStyle(VitalsTheme.warn)
            case .shrinking:
                Image(systemName: "arrow.down").foregroundStyle(VitalsTheme.ink4)
            case .steady:
                // A healthy reading needs no marker beyond a neutral dash.
                Text("–").foregroundStyle(VitalsTheme.ink4)
            }
        }
        .font(.system(size: 9, weight: .bold))
        .accessibilityLabel(growth.accessibilityDescription)
    }
}
