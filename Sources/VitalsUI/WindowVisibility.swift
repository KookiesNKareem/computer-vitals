import AppKit
import Combine
import SwiftUI

/// Reports whether a window is genuinely being looked at.
///
/// A glance surface nobody is looking at should cost nothing, and "nobody is looking" has three
/// distinct forms that need three different signals:
///
/// - **closed or torn down** - SwiftUI's `onDisappear`
/// - **minimised, or fully covered by another window** - AppKit's occlusion state, which
///   `onDisappear` does *not* report; a covered window keeps its view alive and would otherwise
///   keep sampling forever behind whatever is in front of it
/// - **the whole app hidden** - `NSApplication.didHide`
///
/// Each window reports its own visibility under its own identifier, and the view model samples
/// while *any* of them is visible. Without the identifier, closing a second window - the
/// diagnostics window, when it was still shipped - would stop sampling for the dashboard still
/// open behind it.
struct WindowVisibilityReporter: ViewModifier {
    let windowID: String
    let model: VitalsViewModel

    /// The window this view is hosted in, captured on appear.
    @State private var host: NSWindow?

    func body(content: Content) -> some View {
        content
            .background(WindowReader { host = $0 })
            .onAppear { report() }
            .onDisappear { model.setWindowVisible(windowID, false) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
                // Fires for every window in the app, so only react to our own.
                guard let window = notification.object as? NSWindow, window === host else { return }
                report()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
                model.setWindowVisible(windowID, false)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
                report()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === host else { return }
                model.setWindowVisible(windowID, false)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === host else { return }
                report()
            }
    }

    private func report() {
        // Before the host is known, assume visible: the window is on screen and the alternative
        // is a dashboard that never samples.
        guard let host else {
            model.setWindowVisible(windowID, true)
            return
        }
        let isOnScreen = host.occlusionState.contains(.visible) && !host.isMiniaturized
        model.setWindowVisible(windowID, isOnScreen)
    }
}

/// Finds the `NSWindow` hosting a SwiftUI view.
///
/// SwiftUI has no first-class way to ask "which window am I in", and occlusion state is a
/// property of the window rather than of the scene.
private struct WindowReader: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The window is not attached yet during makeNSView.
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(view.window) }
    }
}

extension View {
    /// Ties this window's sampling to whether it is actually visible.
    func reportsWindowVisibility(id: String, to model: VitalsViewModel) -> some View {
        modifier(WindowVisibilityReporter(windowID: id, model: model))
    }
}

