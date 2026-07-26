import SwiftUI
import VitalsCore

/// Window identifiers used by this app.
///
/// `diagnostics` names a window the app no longer declares. The diagnostics view is still in
/// the codebase but is not part of the shipped interface, and it keeps its identifier so the
/// dormant implementation stays whole and re-adding a scene stays a one-line change. Only
/// identifiers with a `Window` scene in `VitalsScenes` can actually be opened.
public enum VitalsWindow: String {
    case dashboard
    case diagnostics
}

/// The scene graph.
///
/// Kept in the library rather than the executable so the whole presentation layer is one
/// testable unit and the `@main` entry point stays a single declaration. It is also what
/// makes a menu-bar scene a later addition rather than a rewrite: it would be another
/// scene over the same view model, with no change to the data layer.
public struct VitalsScenes: Scene {
    @State private var model: VitalsViewModel
    /// Guarantees the app always has a window to show. See `VitalsAppDelegate`.
    @NSApplicationDelegateAdaptor(VitalsAppDelegate.self) private var appDelegate

    public init(model: VitalsViewModel? = nil) {
        _model = State(initialValue: model ?? VitalsViewModel())
    }

    public var body: some Scene {
        Window("Computer Vitals", id: VitalsWindow.dashboard.rawValue) {
            DashboardView(model: model)
                // Dark chrome to match the surface, rather than a light titlebar above a
                // near-black window.
                .preferredColorScheme(.dark)
                // Resolves the palette from the reader's contrast setting once, at the root of
                // each window, so every view below gets a consistent surface.
                .vitalsPalette()
        }
        .defaultSize(width: VitalsTheme.Layout.defaultWidth, height: VitalsTheme.Layout.defaultHeight)
        // Standard Mac behaviour: window size and position are restored between launches.
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .toolbar) {
                // The single owner of Command-R. The header button deliberately declares no
                // shortcut, and both are disabled on the same condition, so the chord and the
                // control can never disagree about whether a refresh is allowed.
                Button("Refresh") { Task { await model.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.manualRefreshAvailable || model.isRefreshing)
            }
            // Nothing in this product prints, and the default menu implies otherwise.
            CommandGroup(replacing: .printItem) {}
        }

        // The diagnostics window is deliberately not declared. `DiagnosticsView` is retained,
        // but with no scene there is no Window-menu entry, no Command-D, and no restoration
        // entry, so nothing in the shipped app can bring it on screen.

        Settings {
            SettingsView(model: model)
                .preferredColorScheme(.dark)
        }
    }
}
