import XCTest

@testable import VitalsUI

/// What the app declares it can show.
///
/// A SwiftUI `Scene` graph is not introspectable at runtime - there is no way to ask a built
/// app for its windows or its menu shortcuts - so this reads the declaration itself. That is
/// deliberate: the thing worth guarding is exactly what `VitalsScenes` writes down, and a
/// hand-maintained mirror of it would be the first thing to drift.
///
/// The diagnostics view is retained in the codebase but is not part of the shipped interface.
/// Declaring a window for it would restore its Window-menu entry, its Command-D shortcut, and
/// its restoration entry all at once, which is precisely what these tests exist to catch.
final class VitalsScenesTests: XCTestCase {
    private var sceneSource = ""
    private var dashboardSource = ""

    override func setUpWithError() throws {
        sceneSource = try Self.source(at: "Sources/VitalsUI/VitalsScenes.swift")
        dashboardSource = try Self.source(at: "Sources/VitalsUI/Dashboard/DashboardView.swift")
    }

    /// Exactly one window, and it is the dashboard.
    func testTheAppDeclaresOnlyTheDashboardWindow() {
        let windows = Self.matches(of: #"^\s*Window\("#, in: sceneSource)
        XCTAssertEqual(windows.count, 1, "expected one Window scene, found \(windows.count)")
        XCTAssertTrue(
            sceneSource.contains("Window(\"Computer Vitals\", id: VitalsWindow.dashboard.rawValue)"),
            "the one window must be the dashboard"
        )
        XCTAssertEqual(
            Self.matches(of: #"^\s*Settings \{"#, in: sceneSource).count,
            1,
            "Settings is the app's only other scene"
        )
    }

    /// Command-R is the only chord the scene graph claims. Command-D must not come back.
    func testRefreshIsTheOnlyKeyboardShortcutTheSceneGraphClaims() {
        let shortcuts = Self.matches(of: #"\.keyboardShortcut\([^)]*\)"#, in: sceneSource)
        XCTAssertEqual(
            shortcuts,
            [#".keyboardShortcut("r", modifiers: .command)"#],
            "the scene graph claims an unexpected set of shortcuts"
        )
        XCTAssertFalse(
            sceneSource.contains(#"keyboardShortcut("d""#),
            "Command-D must not open anything"
        )
    }

    /// No scene, so no way in: no `DiagnosticsView`, no diagnostics identifier, no menu title.
    func testNoSceneCanShowDiagnostics() {
        XCTAssertFalse(
            sceneSource.contains("DiagnosticsView("),
            "no scene may construct the diagnostics view"
        )
        XCTAssertFalse(
            sceneSource.contains("VitalsWindow.diagnostics"),
            "no scene may claim the diagnostics identifier"
        )
        XCTAssertFalse(
            sceneSource.contains(#"Window("Diagnostics"#),
            "a diagnostics window would restore the Window-menu entry"
        )
    }

    /// The dashboard opens no windows at all, so no control, label, or help text routes there.
    func testTheDashboardOffersNoRouteToAnotherWindow() {
        XCTAssertFalse(
            dashboardSource.contains("openWindow("),
            "the dashboard must not open a second window"
        )
        XCTAssertFalse(
            dashboardSource.lowercased().contains("diagnostic"),
            "the dashboard must not name diagnostics in a control, help string, or label"
        )
    }

    /// The dashboard carries the quota and system columns, and nothing else.
    func testTheDashboardCarriesNoProcessPanel() {
        XCTAssertFalse(
            dashboardSource.contains("ProcessPanel("),
            "the process panel is dormant and must not be built by the dashboard"
        )
        XCTAssertTrue(dashboardSource.contains("QuotaColumn("), "quota is still on the dashboard")
        XCTAssertTrue(dashboardSource.contains("SystemColumn("), "system is still on the dashboard")
    }

    // MARK: - Reading the declaration

    /// Resolves a repository path from this file's own location, so the test is independent of
    /// the working directory `swift test` happens to be run from.
    private static func source(at path: String, file: StaticString = #filePath) throws -> String {
        let root = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()  // VitalsUITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repository root
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range, in: text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) }
        }
    }
}
