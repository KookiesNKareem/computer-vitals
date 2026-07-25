import SwiftUI

/// The control hierarchy.
///
/// One place decides how every button in the product is sized, shaped, spaced, focused,
/// hovered, pressed, and disabled, so an equivalent action looks and behaves the same on
/// the daily window, in diagnostics, in Settings, and in first-run.
///
/// Native behaviour is preserved deliberately. Segmented pickers, checkboxes, and the
/// window chrome stay as macOS draws them - they carry keyboard and VoiceOver behaviour
/// that a hand-drawn substitute would have to re-earn. What is unified here is the
/// product's *own* buttons, which previously ranged from `.borderless` to `.link` to
/// unstyled depending on where they happened to be.
public enum ControlRole {
    /// The one action that moves the user forward. At most one per surface.
    case primary
    /// A normal action.
    case secondary
    /// A low-emphasis action that sits inside dense content, such as a panel accessory.
    case quiet
    /// An icon-only action in a toolbar or header.
    case icon
}

public enum ControlMetrics {
    /// Minimum hit target. Comfortably above the 20pt macOS controls are usually drawn at,
    /// because these sit in a dense instrument surface where a near-miss is annoying.
    public static let minimumHitHeight: CGFloat = 24
    public static let minimumIconHitSize: CGFloat = 26
    public static let corner: CGFloat = 6
    public static let horizontalPadding: CGFloat = 10
    public static let iconSize: CGFloat = 11
    /// Gap between an icon and its label, everywhere one appears.
    public static let iconLabelGap: CGFloat = 5
}

/// The product's button style.
public struct VitalsButtonStyle: ButtonStyle {
    let role: ControlRole
    @Environment(\.vitalsPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    public init(role: ControlRole = .secondary) {
        self.role = role
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(labelFont)
            .foregroundStyle(foreground(pressed: configuration.isPressed))
            .padding(.horizontal, role == .icon ? 0 : ControlMetrics.horizontalPadding)
            .frame(
                minWidth: role == .icon ? ControlMetrics.minimumIconHitSize : nil,
                minHeight: role == .icon
                    ? ControlMetrics.minimumIconHitSize : ControlMetrics.minimumHitHeight
            )
            .background(background(pressed: configuration.isPressed))
            .overlay(
                RoundedRectangle(cornerRadius: ControlMetrics.corner)
                    .strokeBorder(border(pressed: configuration.isPressed), lineWidth: palette.hairlineWidth)
            )
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.corner))
            .contentShape(RoundedRectangle(cornerRadius: ControlMetrics.corner))
            .onHover { isHovering = $0 }
            // A visible focus ring on every button, so the keyboard path is never invisible.
            .focusable(isEnabled)
            .focusEffectDisabled(false)
            // Pressed state is a value change, not an animation, so it stays honest under
            // reduced motion and costs nothing when idle.
            .opacity(isEnabled ? 1 : 0.45)
    }

    private var labelFont: Font {
        switch role {
        case .primary, .secondary: VitalsTheme.text(12, weight: .medium)
        case .quiet: VitalsTheme.text(11, weight: .medium)
        case .icon: .system(size: ControlMetrics.iconSize, weight: .semibold)
        }
    }

    private func foreground(pressed: Bool) -> Color {
        switch role {
        case .primary:
            // Dark ink on the accent fill: the accent is bright enough that white on it
            // would be the only failing pair in the palette.
            return palette.background
        case .secondary:
            return pressed ? palette.ink : palette.ink2
        case .quiet, .icon:
            if pressed { return palette.ink }
            return isHovering ? palette.ink2 : palette.ink3
        }
    }

    private func background(pressed: Bool) -> Color {
        switch role {
        case .primary:
            return pressed ? palette.accent.opacity(0.82) : palette.accent
        case .secondary:
            if pressed { return palette.panelRaised }
            return isHovering ? palette.panelRaised.opacity(0.75) : palette.panelRaised.opacity(0.45)
        case .quiet, .icon:
            if pressed { return palette.panelRaised }
            return isHovering ? palette.panelRaised.opacity(0.6) : .clear
        }
    }

    private func border(pressed: Bool) -> Color {
        switch role {
        case .primary: return .clear
        case .secondary: return palette.hairline
        case .quiet, .icon: return isHovering || pressed ? palette.hairline : .clear
        }
    }
}

extension View {
    /// Applies the product's button style.
    public func vitalsButton(_ role: ControlRole = .secondary) -> some View {
        buttonStyle(VitalsButtonStyle(role: role))
    }
}

/// A button with an icon and a label, with the icon-to-label gap fixed in one place so it
/// is identical wherever the pattern appears.
struct ControlLabel: View {
    let title: String
    var systemImage: String?
    /// Hides the title at narrow widths while keeping it as the accessibility name.
    var showsTitle: Bool = true

    var body: some View {
        HStack(spacing: ControlMetrics.iconLabelGap) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: ControlMetrics.iconSize, weight: .semibold))
                    // Symbol weights are set here rather than per call site so every icon in the
                    // product has the same optical weight.
                    .imageScale(.medium)
            }
            if showsTitle {
                Text(title)
            }
        }
        .accessibilityLabel(title)
    }
}

/// The product's segmented control.
///
/// A thin wrapper over the native picker rather than a replacement: it keeps arrow-key
/// navigation and VoiceOver behaviour, and only fixes the sizing and label font so it
/// matches the buttons beside it.
struct VitalsSegmentedPicker<Value: Hashable & CaseIterable>: View
where Value.AllCases: RandomAccessCollection {
    let label: String
    @Binding var selection: Value
    let title: (Value) -> String
    var width: CGFloat = 150

    var body: some View {
        Picker(label, selection: $selection) {
            ForEach(Array(Value.allCases), id: \.self) { value in
                Text(title(value)).tag(value)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: width)
        .accessibilityLabel(label)
    }
}
