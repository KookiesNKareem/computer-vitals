import Foundation
import OSLog
import VitalsCore

/// Measures launch to first paint, using the app's own process sampler.
///
/// Reading the interval from inside the process is what makes the number honest: an
/// external harness has to spawn something on both sides of the measurement, and that
/// overhead lands squarely inside a figure that is only a few hundred milliseconds. Here
/// the start instant comes from the kernel's own record of when this process began, and the
/// end instant is the first frame, so nothing but the app is being timed.
///
/// Off unless asked for, and it writes one line to standard error rather than to any file.
/// See `docs/PERFORMANCE.md` for the commands that use it.
public enum LaunchMetric {
    private static let isEnabled = ProcessInfo.processInfo.environment["CV_LAUNCH_METRIC"] == "1"
    private static let exitsAfterFirstPaint =
        ProcessInfo.processInfo.environment["CV_EXIT_AFTER_FIRST_PAINT"] == "1"

    /// Guards against reporting twice if the view reappears.
    private nonisolated(unsafe) static var hasReported = false

    /// Unified logging, because an app launched through LaunchServices has no terminal to
    /// write to - `open` discards standard error entirely, so a `print` here would measure
    /// something and then throw the answer away.
    private static let logger = Logger(
        subsystem: "dev.josephchen.ComputerVitals", category: "performance"
    )

    /// Called from the dashboard's first appearance.
    @MainActor
    public static func reportFirstPaint() {
        guard isEnabled, !hasReported else { return }
        hasReported = true

        let sampler = ProcessSampler()
        let reading = sampler.read()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let own = reading.samples.first(where: { $0.key.pid == ownPID }) else {
            logger.notice("launch-to-first-paint: unavailable")
            return
        }
        let milliseconds = (reading.uptime - own.key.startedAtUptime) * 1_000
        let formatted = String(format: "%.1f", milliseconds)
        // Public rather than private: this is a duration, not anything about the user.
        logger.notice("launch-to-first-paint: \(formatted, privacy: .public) ms")
        // Also to stderr, which is what a direct run from a terminal can see.
        FileHandle.standardError.write(Data("launch-to-first-paint: \(formatted) ms\n".utf8))

        if exitsAfterFirstPaint {
            // Flush before leaving, or the line races the exit.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                exit(0)
            }
        }
    }
}
