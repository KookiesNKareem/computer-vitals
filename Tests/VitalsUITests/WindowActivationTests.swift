import XCTest

@testable import VitalsUI

/// When this app is allowed to take focus.
///
/// A background utility that samples on a timer must never pull itself in front of whatever
/// the reader is doing. Only two events may bring a window forward - launch and reopen - and
/// both are the user asking for the app by name. Sampling, refreshing, and every timer tick
/// underneath them are silent.
///
/// This is asserted against the source because the failure mode is a single stray
/// `makeKeyAndOrderFront` or `NSApp.activate` added to a refresh path, which no runtime
/// assertion in a headless test would ever reach.
final class WindowActivationTests: XCTestCase {
    /// Calls that can move focus or reorder windows.
    private let activatingCalls = [
        "makeKeyAndOrderFront",
        "orderFront",
        "orderFrontRegardless",
        "activate(",
        "activateIgnoringOtherApps",
        "requestUserAttention",
    ]

    /// Only the delegate may touch focus at all.
    func testOnlyTheAppDelegateCanBringAWindowForward() throws {
        for file in try Self.swiftFiles(under: "Sources") {
            let source = try String(contentsOf: file, encoding: .utf8)
            let isDelegate = file.lastPathComponent == "VitalsAppDelegate.swift"
            for call in activatingCalls where source.contains(call) {
                XCTAssertTrue(
                    isDelegate,
                    "\(file.lastPathComponent) calls \(call); focus belongs to VitalsAppDelegate alone"
                )
            }
        }
    }

    /// And it may only do so from launch and reopen - never from a sampling or refresh path.
    func testTheDelegateBringsAWindowForwardOnlyForLaunchAndReopen() throws {
        let source = try Self.source(at: "Sources/VitalsUI/VitalsAppDelegate.swift")
        let callers = Self.functionsContaining("makeKeyAndOrderFront", in: source)
        XCTAssertEqual(
            callers, ["ensureWindowVisible"],
            "only ensureWindowVisible may bring a window forward"
        )
        let entryPoints = Self.functionsContaining("ensureWindowVisible()", in: source)
        XCTAssertEqual(
            Set(entryPoints),
            ["applicationDidFinishLaunching", "applicationShouldHandleReopen"],
            "launch and reopen are the only events that may take focus"
        )
    }

    /// The refresh path is model work. Nothing in it reaches AppKit, so it cannot take focus.
    func testRefreshingTouchesNoAppKit() throws {
        let source = try Self.source(at: "Sources/VitalsUI/ViewModel/VitalsViewModel.swift")
        XCTAssertFalse(source.contains("import AppKit"), "the view model must stay AppKit-free")
        XCTAssertFalse(source.contains("NSApp"), "the view model must not reach the application")
    }

    // MARK: - Reading the declaration

    /// Names the functions whose body contains `needle`, by tracking `func` lines. Good enough
    /// for these files, which are flat and small; a false positive here fails loudly rather
    /// than silently passing.
    private static func functionsContaining(_ needle: String, in source: String) -> [String] {
        var current: String?
        var found: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            if let range = line.range(of: #"func \w+"#, options: .regularExpression) {
                current = String(line[range].dropFirst(5))
            } else if line.contains(needle), let name = current, !found.contains(name) {
                found.append(name)
            }
        }
        return found
    }

    private static func repositoryRoot(file: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()  // VitalsUITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repository root
    }

    private static func source(at path: String) throws -> String {
        try String(contentsOf: repositoryRoot().appendingPathComponent(path), encoding: .utf8)
    }

    private static func swiftFiles(under path: String) throws -> [URL] {
        let root = repositoryRoot().appendingPathComponent(path)
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        let files = (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, "found no sources under \(path)")
        return files
    }
}
