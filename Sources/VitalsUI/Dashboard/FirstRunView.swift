import SwiftUI
import VitalsCore

/// First launch.
///
/// Not a blank screen, and not a wall of setup. System readings need no credential at
/// all, so they are live the instant the window opens; the only choice is which
/// providers to watch. Computer Vitals never asks for a password and never asks again.
struct FirstRunView: View {
    @Bindable var model: VitalsViewModel
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: VitalsTheme.Layout.gutter) {
            Panel(title: "Setup") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choose which providers to watch")
                        .font(VitalsTheme.text(15, weight: .semibold))
                        .foregroundStyle(VitalsTheme.ink)
                    Text(
                        "System readings are already live below - they need no account and no "
                            + "network. Pick your providers once and Computer Vitals never asks "
                            + "again, and never asks for a password."
                    )
                    .font(VitalsTheme.text(12))
                    .foregroundStyle(VitalsTheme.ink2)
                    .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 8) {
                        MicroLabel(text: "Available now")
                        ForEach(QuotaProvider.v1Providers) { provider in
                            Toggle(isOn: binding(for: provider)) {
                                Text(provider.defaultLabel)
                                    .font(VitalsTheme.text(12, weight: .medium))
                                    .foregroundStyle(VitalsTheme.ink2)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }

                    FutureProvidersNote()

                    Button("Continue") { model.completeSetup() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.preferences.enabledProviders.isEmpty)
                }
            }

            // Live from the first frame: this is the point of showing setup and readings
            // together rather than gating the window behind configuration.
            SystemColumn(
                module: model.vitals.system,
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
/// They are disabled controls, never errors. While disabled they are absent from the
/// query entirely, so nothing is contacted on their behalf and they generate no failure.
struct FutureProvidersNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MicroLabel(text: "Not available yet")
            HStack(spacing: 10) {
                ForEach(QuotaProvider.futureProviders) { provider in
                    Text(provider.defaultLabel)
                        .font(VitalsTheme.text(11))
                        .foregroundStyle(VitalsTheme.ink4)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            VitalsTheme.panelRaised, in: RoundedRectangle(cornerRadius: 5)
                        )
                        .accessibilityLabel("\(provider.defaultLabel), not available in this version")
                }
                Spacer(minLength: 0)
            }
            Text("These are not queried and produce no errors while unavailable.")
                .font(VitalsTheme.text(10))
                .foregroundStyle(VitalsTheme.ink4)
        }
    }
}
