import Foundation

/// Outcome of one attempt to run the quota tool.
public enum QuotaRunOutcome: Sendable {
    case success(Data)
    /// The tool ran and failed. Exit status and whatever it wrote are carried for
    /// diagnostics only.
    case failed(exitCode: Int32, stderr: String, stdout: Data)
    /// The tool exceeded its bounded timeout and was terminated.
    case timedOut
    /// The tool is not installed.
    case notInstalled
}

/// Runs the quota tool. A protocol so every degraded path - missing binary,
/// malformed output, timeout, rate limit, signed out, unsupported schema - is
/// reproducible in a test without a real subprocess.
public protocol QuotaRunning: Sendable {
    /// The bounded timeout this runner enforces, so callers can describe it honestly
    /// without hard-coding a number that might not match.
    var timeout: TimeInterval { get }
    func run(providers: [QuotaProvider]) async -> QuotaRunOutcome
}

/// The one subprocess in the product.
///
/// Every system metric is read natively in-process; this is the only place
/// Computer Vitals spawns anything, and the boundary is deliberately narrow:
///
/// - launched with an argument array, never a shell string, so no interpolation
///   path exists;
/// - absolute path resolved once and pinned, so there is no `PATH` lookup per call;
/// - `--full` is never passed, because it returns account identity the product does
///   not need, and `--allow-keychain-prompt` is never passed, so no system password
///   dialog can appear;
/// - stdin closed, output buffer bounded, bounded timeout, never on the main thread.
public struct QuotaProcessRunner: QuotaRunning {
    /// Absolute path to the tool, resolved once at construction.
    public let executableURL: URL?
    public let timeout: TimeInterval
    /// The already-filtered child environment. Holding this rather than the whole inherited
    /// environment ensures unrelated values are never retained or passed to the tool.
    private let environment: [String: String]
    /// Hard ceiling on captured output. Quota output is a few kilobytes; anything
    /// approaching this is a malfunction, not a reading.
    static let maximumOutputBytes = 1 << 20

    /// Locations searched once at launch. `PATH` is consulted only here, never per call.
    static let searchPaths: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            home.appendingPathComponent(".npm-global/bin").path,
            home.appendingPathComponent(".local/bin").path,
        ]
    }()

    public init(timeout: TimeInterval = 4, executableURL: URL? = nil) {
        let resolvedURL = executableURL ?? Self.locateQuotaTool()
        self.timeout = timeout
        self.executableURL = resolvedURL
        environment = resolvedURL.map {
            Self.childEnvironment(
                inherited: ProcessInfo.processInfo.environment,
                executableURL: $0
            )
        } ?? [:]
    }

    /// Test seam for faithfully exercising a Finder-style environment without changing the
    /// process running the test.
    init(
        timeout: TimeInterval = 4,
        executableURL: URL?,
        inheritedEnvironment: [String: String],
        runtimeSearchPaths: [String]
    ) {
        self.timeout = timeout
        self.executableURL = executableURL
        environment = executableURL.map {
            Self.childEnvironment(
                inherited: inheritedEnvironment,
                executableURL: $0,
                runtimeSearchPaths: runtimeSearchPaths
            )
        } ?? [:]
    }

    public var isInstalled: Bool { executableURL != nil }

    static func locateQuotaTool(name: String = "quota-axi") -> URL? {
        var candidates: [String] = []
        // A user-level npm prefix is where this tool actually installs, so it is
        // searched before the system directories.
        let home = FileManager.default.homeDirectoryForCurrentUser
        candidates.append(home.appendingPathComponent(".npm-global/bin/\(name)").path)
        candidates.append(home.appendingPathComponent(".local/bin/\(name)").path)
        candidates += searchPaths.map { $0 + "/" + name }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { String($0) + "/" + name }
        }
        // Symlinks are deliberately left unresolved. A package-manager-installed tool
        // is a stable symlink pointing into a versioned directory, so pinning the
        // resolved target would break the moment the tool updated itself.
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate).standardizedFileURL
        }
        return nil
    }

    public func run(providers: [QuotaProvider]) async -> QuotaRunOutcome {
        guard let executableURL else { return .notInstalled }
        // An empty provider list must never become an unscoped query: with no
        // `--provider` argument the tool would query every provider it knows,
        // including the ones this product keeps disabled.
        guard !providers.isEmpty else {
            return .success(Data(#"{"schemaVersion":2,"providers":[]}"#.utf8))
        }

        let arguments = [
            "--provider", providers.map(\.rawValue).joined(separator: ","),
            "--json",
        ]

        return await withCheckedContinuation { continuation in
            // Resumed at most once: whichever of completion or timeout happens first
            // wins, and the loser is a no-op.
            let gate = ResumeGate(continuation: continuation)
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = errorPipe
            process.standardInput = FileHandle.nullDevice
            // A minimal environment: the tool needs HOME to find its own local auth
            // sources and PATH to find its runtime, and nothing else this app holds.
            process.environment = environment

            do {
                try process.run()
            } catch {
                gate.finish(Self.launchFailure(error, executableURL: executableURL))
                return
            }

            let collector = OutputCollector(
                outputHandle: outputPipe.fileHandleForReading,
                errorHandle: errorPipe.fileHandleForReading,
                limit: Self.maximumOutputBytes
            )

            process.terminationHandler = { finished in
                let captured = collector.finish()
                if finished.terminationStatus == 0 {
                    gate.finish(.success(captured.stdout))
                } else {
                    gate.finish(
                        .failed(
                            exitCode: finished.terminationStatus,
                            stderr: String(decoding: captured.stderr, as: UTF8.self),
                            stdout: captured.stdout
                        )
                    )
                }
            }

            // Bounded timeout. One slow call must never block the window, and the child
            // is terminated rather than left running.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard process.isRunning else { return }
                process.terminate()
                // SIGTERM is a request. If it is ignored, stop waiting on it.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
                gate.finish(.timedOut)
            }
        }
    }

    /// How a launch that never started is reported.
    ///
    /// The path was resolved and checked executable at construction, so "not installed" is
    /// only true when the file has gone since. Reporting every launch failure that way sends
    /// the reader off to reinstall a tool that is sitting right where it was: a permissions
    /// change or an interpreter that cannot be resolved is a failure, and is reported as one.
    ///
    /// The file is asked rather than the error, because Foundation reports a file that has
    /// gone and a file that is present but cannot be executed with the same `NSFileNoSuchFile`
    /// error - so the error alone cannot tell the two apart. The exit code is a placeholder:
    /// nothing exited, and it reaches diagnostics only.
    static func launchFailure(_ error: Error, executableURL: URL) -> QuotaRunOutcome {
        guard FileManager.default.fileExists(atPath: executableURL.path) else {
            return .notInstalled
        }
        return .failed(
            exitCode: -1,
            stderr: (error as NSError).localizedDescription,
            stdout: Data()
        )
    }

    /// The narrow child environment plus a PATH that can execute the pinned tool's runtime.
    ///
    /// Finder and Spotlight do not launch apps through a login shell. Their PATH normally
    /// contains only system directories, so an npm executable can be found at its explicit
    /// user-level location yet fail its `#!/usr/bin/env node` shebang. Keep the environment
    /// minimal, but include the pinned tool's directory and the same bounded runtime locations
    /// used for discovery. Order is stable and duplicates are removed.
    static func childEnvironment(
        inherited: [String: String],
        executableURL: URL,
        runtimeSearchPaths: [String] = searchPaths
    ) -> [String: String] {
        var environment: [String: String] = [:]
        for key in ["HOME", "LANG", "TMPDIR", "USER"] {
            if let value = inherited[key] { environment[key] = value }
        }

        let inheritedPaths = inherited["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        var seen: Set<String> = []
        let paths = (
            [executableURL.deletingLastPathComponent().path]
                + runtimeSearchPaths
                + inheritedPaths
        ).filter { !$0.isEmpty && seen.insert($0).inserted }
        environment["PATH"] = paths.joined(separator: ":")
        return environment
    }
}

/// Guarantees a continuation resumes exactly once even though completion and
/// timeout race.
private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<QuotaRunOutcome, Never>?

    init(continuation: CheckedContinuation<QuotaRunOutcome, Never>) {
        self.continuation = continuation
    }

    func finish(_ outcome: QuotaRunOutcome) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: outcome)
    }
}

/// Drains both pipes concurrently with a hard byte ceiling.
///
/// Reading to end of file on one pipe while the other fills would deadlock, and an
/// unbounded read would let a malfunctioning tool exhaust memory.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()
    private let limit: Int

    init(outputHandle: FileHandle, errorHandle: FileHandle, limit: Int) {
        self.limit = limit
        self.outputHandle = outputHandle
        self.errorHandle = errorHandle
        outputHandle.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                appendStandardOutput(data)
            }
        }
        errorHandle.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                appendStandardError(data)
            }
        }
    }

    private let outputHandle: FileHandle
    private let errorHandle: FileHandle

    private func appendStandardOutput(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard stdout.count < limit else { return }
        stdout += data.prefix(limit - stdout.count)
    }

    private func appendStandardError(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard stderr.count < limit else { return }
        stderr += data.prefix(limit - stderr.count)
    }

    func finish() -> (stdout: Data, stderr: Data) {
        outputHandle.readabilityHandler = nil
        errorHandle.readabilityHandler = nil
        // Anything buffered between the last readability callback and exit.
        let trailingOut = (try? outputHandle.readToEnd()) ?? nil
        let trailingErr = (try? errorHandle.readToEnd()) ?? nil
        lock.lock()
        defer { lock.unlock() }
        if let trailingOut { stdout += trailingOut.prefix(max(0, limit - stdout.count)) }
        if let trailingErr { stderr += trailingErr.prefix(max(0, limit - stderr.count)) }
        return (stdout, stderr)
    }
}
