import SwiftUI
import VitalsCore

/// First launch.
///
/// Not a blank screen, and not a wall of setup. System readings need no credential at all,
/// so they are live the instant the window opens; the only choice is which providers to
/// watch. Computer Vitals never asks for a password and never asks again.
struct FirstRunView: View {
    @Bindable var model: VitalsViewModel
    let isCompact: Bool

    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.panel) {
            Panel(title: "Setup") {
                VStack(alignment: .leading, spacing: VitalsTheme.Spacing.element) {
                    Text("Choose which providers to watch")
                        .font(VitalsTheme.text(VitalsTheme.FontSize.cardTitle, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(
                        "System readings are already live below - they need no account and no "
                            + "network. Pick your providers once and Computer Vitals never asks "
                            + "again, and never asks for a password."
                    )
                    .font(VitalsTheme.text(VitalsTheme.FontSize.body))
                    .foregroundStyle(palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
                        MicroLabel(text: "Available now")
                        ForEach(QuotaProvider.v1Providers) { provider in
                            Toggle(isOn: binding(for: provider)) {
                                Text(provider.defaultLabel)
                                    .font(VitalsTheme.text(VitalsTheme.FontSize.body, weight: .medium))
                                    .foregroundStyle(palette.ink2)
                            }
                            // The native checkbox, kept as macOS draws it: it already carries the
                            // keyboard and VoiceOver behaviour a hand-drawn one would have to re-earn.
                            .toggleStyle(.checkbox)
                            // Comfortable to click without the airy rhythm a full control height
                            // would give a list of two.
                            .frame(minHeight: 20, alignment: .leading)
                        }
                    }

                    FutureProvidersNote()

                    HStack(spacing: VitalsTheme.Spacing.row) {
                        Button("Continue") { model.completeSetup() }
                            .vitalsButton(.primary)
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.preferences.enabledProviders.isEmpty)
                        if model.preferences.enabledProviders.isEmpty {
                            QuietNote(
                                text: "Choose at least one provider, or Computer Vitals has no quota to show.",
                                severity: .notable,
                                symbolOverride: "info.circle"
                            )
                        }
                    }
                    .padding(.top, VitalsTheme.Spacing.hairline)
                }
            }

            // Live from the first frame: this is why setup and readings appear together
            // rather than gating the window behind configuration.
            SystemColumn(
                module: model.systemModule,
                isCompact: isCompact,
                criticalDisk: model.criticalDisk
            )
        }
    }

    private func binding(for provider: QuotaProvider) -> Binding<Bool> {
        Binding(
            get: { model.preferences.enabledProviders.contains(provider) },
            set: { isOn in
                if isOn {
                    model.preferences.enabledProviders.insert(provider)
                } else {
                    model.preferences.enabledProviders.remove(provider)
                }
            }
        )
    }
}

/// Future providers, listed once and quietly.
///
/// They are disabled entries, never errors. While disabled they are absent from the query
/// entirely, so nothing is contacted on their behalf and they generate no failure.
struct FutureProvidersNote: View {
    @Environment(\.vitalsPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Spacing.tight) {
            MicroLabel(text: "Not available yet")
            HStack(spacing: VitalsTheme.Spacing.row) {
                ForEach(QuotaProvider.futureProviders) { provider in
                    Text(provider.defaultLabel)
                        .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                        .foregroundStyle(palette.ink4)
                        .padding(.horizontal, VitalsTheme.Spacing.row)
                        .padding(.vertical, 4)
                        .background(
                            palette.panelRaised,
                            in: RoundedRectangle(cornerRadius: ControlMetrics.corner)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ControlMetrics.corner)
                                .strokeBorder(palette.hairline, lineWidth: palette.hairlineWidth)
                        )
                        .accessibilityLabel("\(provider.defaultLabel), not available in this version")
                }
                Spacer(minLength: 0)
            }
            Text("These are not queried and produce no errors while unavailable.")
                .font(VitalsTheme.text(VitalsTheme.FontSize.caption))
                .foregroundStyle(palette.ink4)
        }
    }
}
