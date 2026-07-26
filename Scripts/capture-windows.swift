#!/usr/bin/env swift
// Captures each Computer Vitals window to a PNG, for visual review.
//
//   swift Scripts/capture-windows.swift <output-directory> [window-title-filter] [--pid N]
//
// `--pid` targets one specific process, which is how a freshly built bundle is reviewed
// while an installed copy of the same app stays running and untouched.
//
// Enumerates the running app's on-screen windows and captures each one individually, so
// a review image is the real window rather than a crop of the desktop. Review tooling
// only - it is not part of the app and nothing here runs in it.
//
// Needs Screen Recording permission for the terminal running it. Without it,
// `screencapture` writes a blank or desktop-only image rather than failing, so the script
// checks the result is not uniformly empty and says so.

import AppKit
import Foundation

var arguments = Array(CommandLine.arguments.dropFirst())
var requestedPID: pid_t?
if let flag = arguments.firstIndex(of: "--pid") {
    guard flag + 1 < arguments.count,
          let parsedPID = pid_t(arguments[flag + 1]),
          parsedPID > 0
    else {
        FileHandle.standardError.write(
            Data("--pid requires a positive 32-bit process identifier\n".utf8)
        )
        exit(2)
    }
    requestedPID = parsedPID
    arguments.removeSubrange(flag...(flag + 1))
    guard !arguments.contains("--pid") else {
        FileHandle.standardError.write(Data("--pid may only be specified once\n".utf8))
        exit(2)
    }
}
let outputDirectory = arguments.first ?? ".scratch"
let titleFilter = arguments.count > 1 ? arguments[1] : nil
try? FileManager.default.createDirectory(
    atPath: outputDirectory, withIntermediateDirectories: true
)

let appName = "Computer Vitals"
let targetPID: pid_t
if let requestedPID {
    targetPID = requestedPID
} else if let app = NSWorkspace.shared.runningApplications.first(where: {
    $0.localizedName == appName || $0.bundleIdentifier == "dev.josephchen.ComputerVitals"
}) {
    targetPID = app.processIdentifier
} else {
    FileHandle.standardError.write(Data("\(appName) is not running; launch it first\n".utf8))
    exit(1)
}

// `.optionAll` rather than `.optionOnScreenOnly`: the on-screen list is scoped to the
// caller's Space, so a window sitting on another desktop - which is normal when this runs
// from a full-screen terminal - would look as though it did not exist.
let listOptions = CGWindowListOption(arrayLiteral: .optionAll, .excludeDesktopElements)
guard let windows = CGWindowListCopyWindowInfo(listOptions, kCGNullWindowID) as? [[String: Any]] else {
    FileHandle.standardError.write(Data("could not enumerate windows\n".utf8))
    exit(1)
}

struct Target {
    let id: CGWindowID
    let title: String
    let width: Int
    let height: Int
}

let targets: [Target] = windows.compactMap { window in
    guard let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t,
          ownerPID == targetPID,
          let id = window[kCGWindowNumber as String] as? CGWindowID,
          let bounds = window[kCGWindowBounds as String] as? [String: Any],
          let width = bounds["Width"] as? Double,
          let height = bounds["Height"] as? Double,
          // Skip the tiny helper surfaces AppKit keeps around.
          width > 200, height > 200
    else { return nil }
    let title = (window[kCGWindowName as String] as? String) ?? "untitled"
    if let titleFilter, !title.localizedCaseInsensitiveContains(titleFilter) { return nil }
    return Target(id: id, title: title, width: Int(width), height: Int(height))
}

guard !targets.isEmpty else {
    FileHandle.standardError.write(Data("no matching windows found\n".utf8))
    exit(1)
}

var failures = 0
for target in targets {
    let safeTitle = target.title
        .replacingOccurrences(of: " ", with: "-")
        .filter { $0.isLetter || $0.isNumber || $0 == "-" }
    let path = (outputDirectory as NSString)
        .appendingPathComponent("\(safeTitle.isEmpty ? "window" : safeTitle)-\(target.width)x\(target.height).png")

    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    // -x silences the shutter, -o omits the window shadow so the edges are the window's own.
    capture.arguments = ["-x", "-o", "-l", String(target.id), path]
    try capture.run()
    capture.waitUntilExit()

    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    let size = (attributes?[.size] as? Int) ?? 0
    if capture.terminationStatus != 0 || size < 2_048 {
        let message = "failed to capture \"\(target.title)\" (\(size) bytes). "
            + "Screen Recording permission is usually the cause.\n"
        FileHandle.standardError.write(Data(message.utf8))
        failures += 1
        continue
    }
    print("captured \(path)  (\(target.width)x\(target.height), \(size / 1024) KB)")
}

exit(failures == 0 ? 0 : 1)
