import SwiftUI
import VitalsCore

/// Settings.
///
/// Deliberately small: which providers to watch, how processes are grouped. There is no
/// thermal setting because there is no thermal metric, and there is no sign-in because
/// Computer Vitals never handles a credential.
public struct SettingsView: View {
    @Bindable var model: VitalsViewModel

    public init(model: VitalsViewModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section("Providers") {
                ForEach(QuotaProvider.v1Providers) { provider in
                    Toggle(provider.defaultLabel, isOn: binding(for: provider))
                }
                Text("Only the providers enabled here are queried. A disabled provider is never contacted.")
                    .font(VitalsTheme.text(11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Not available yet") {
                ForEach(QuotaProvider.futureProviders) { provider in
                    // Disabled controls, never errors. While unavailable they are absent from
                    // the query entirely, so nothing is contacted on their behalf.
                    Toggle(provider.defaultLabel, isOn: .constant(false))
                        .disabled(true)
                        .help("Not supported in this version. Not queried, and produces no errors.")
                }
            }

            Section("Processes") {
                Toggle("Group helper processes", isOn: $model.preferences.rollUpHelpers)
                Text(
                    "Grouping reveals a suite's real total. Ungrouped, a browser's twenty web-content "
                        + "processes occupy twenty rows and their combined footprint is invisible."
                )
                .font(VitalsTheme.text(11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                Picker("Default sort order", selection: $model.preferences.processSortOrder) {
                    ForEach(ProcessSortOrder.allCases, id: \.self) { order in
                        Text(order.label).tag(order)
                    }
                }
            }

            Section("Privacy") {
                Text(
                    "Every reading stays on this Mac. There is no telemetry, no analytics, no crash "
                        + "reporting, no account, and no network listener. Process names are shown but "
                        + "never written to disk, and no thermal metric is collected anywhere."
                )
                .font(VitalsTheme.text(11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        // Tall enough for the whole form. Without a minimum height the Settings scene opens
        // shorter than its content and clips the last section, which is not scrollable at that
        // size.
        .frame(minWidth: 460, minHeight: 600)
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
