import AppKit
import SwiftUI

/// Keeps the promise that launching Computer Vitals shows Computer Vitals.
///
/// A utility opened from Spotlight or the Dock must always end up with a window. Two
/// standard macOS behaviours can otherwise leave it running with nothing on screen:
///
/// 1. **State restoration.** If the app quits while its window is closed, Cocoa restores
///    "no windows" on the next launch. `NSQuitAlwaysKeepsWindows` is set to false in
///    `Info.plist` to opt out of that, and this delegate is the belt to that braces.
/// 2. **Reopen.** Clicking the Dock icon, or launching again from Spotlight, sends a
///    reopen rather than starting a second copy. If every window has been closed, that
///    reopen has to actually bring one back.
///
/// Neither case is hypothetical: the missing-window state was reproduced during
/// development, and the app looked launched while showing nothing at all.
@MainActor
public final class VitalsAppDelegate: NSObject, NSApplicationDelegate {
    /// Never restore window state, whatever a stale saved-state bundle on disk says.
    public func applicationSupportsSecureRestorableState(_ application: NSApplication) -> Bool {
        false
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // A single-window app has nothing to show if the scene came up windowless. This runs
        // after SwiftUI has had its chance, so in the normal case there is already a window
        // and this does nothing.
        Task { @MainActor [weak self] in
            self?.ensureWindowVisible()
        }
    }

    /// Sent when the app is activated while already running - the Dock click and the second
    /// Spotlight launch. Returning true asks AppKit to bring the existing window back rather
    /// than starting a second copy.
    public func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows: Bool
    ) -> Bool {
        if !hasVisibleWindows { ensureWindowVisible() }
        return true
    }

    /// Brings a real window forward, reopening the scene's window if every one is closed.
    private func ensureWindowVisible() {
        let app = NSApplication.shared
        // Panels and the like are not the product; only a genuine window counts.
        let candidates = app.windows.filter { $0.canBecomeMain }
        if let visible = candidates.first(where: { $0.isVisible }) {
            visible.makeKeyAndOrderFront(nil)
            return
        }
        if let closed = candidates.first {
            closed.makeKeyAndOrderFront(nil)
            return
        }
        // No window exists at all. `newWindowForTab` is not right here; the standard path for
        // a scene-backed window is the New Window responder action, which SwiftUI wires to
        // the singleton Window scene.
        app.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
    }
}
