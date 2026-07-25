import Darwin
import Foundation

/// Per-process CPU and memory, read through libproc.
///
/// This replaces spawning `top` on a timer. `proc_listpids` plus
/// `proc_pid_rusage(RUSAGE_INFO_V4)` returns `ri_phys_footprint` directly - the
/// same figure Activity Monitor shows in its Memory column - with no text to
/// parse and no subprocess to spawn.
///
/// ## What it cannot read, and why that is deliberate
///
/// `proc_pid_rusage` returns EPERM for processes owned by another user. On a
/// typical Mac that is around a fifth of all processes: `kernel_task`,
/// `WindowServer`, and the system daemons. `/usr/bin/top` sees them only because
/// it is installed setuid root.
///
/// Computer Vitals refuses to install a privileged helper or ask for an admin
/// password, so those processes are honestly absent from the process surface and
/// the count of them is reported rather than hidden. Machine-wide CPU and memory
/// come from `host_statistics`, which needs no privilege, so the summary bars stay
/// complete even though the per-process attribution below them does not.
public struct ProcessSampler: Sendable {
    /// Conversion from mach absolute time units to seconds.
    ///
    /// Read from the host rather than assumed: it is 125/3 on this Apple Silicon Mac,
    /// not 1:1. See `MachTimebase` for why getting this wrong is a silent 40x error
    /// rather than a crash.
    private let timebase: MachTimebase

    public init(timebase: MachTimebase = .host) {
        self.timebase = timebase
    }

    public struct Reading: Sendable {
        public let samples: [ProcessSample]
        public let totalProcessCount: Int
        public let unreadableProcessCount: Int
        /// Seconds since boot when this pass ran, used for CPU deltas.
        public let uptime: Double
    }

    public func read() -> Reading {
        let pids = listPIDs()
        var samples: [ProcessSample] = []
        samples.reserveCapacity(pids.count)
        var unreadable = 0

        for pid in pids where pid > 0 {
            guard let usage = rusage(pid) else {
                unreadable += 1
                continue
            }
            // Executable path resolves for nearly every process even when rusage
            // does not, but we only keep the last path component: the executable
            // name is enough to group and name a process, and the rest of the path
            // is unnecessary detail about what the user is doing.
            let name = executableName(pid) ?? "pid \(pid)"
            let startedAt = seconds(fromMachAbsolute: usage.ri_proc_start_abstime)
            samples.append(
                ProcessSample(
                    key: ProcessKey(pid: pid, startedAtUptime: startedAt),
                    executableName: name,
                    cpuSeconds: seconds(fromMachAbsolute: usage.ri_user_time + usage.ri_system_time),
                    footprint: ByteCount(usage.ri_phys_footprint)
                )
            )
        }

        return Reading(
            samples: samples,
            totalProcessCount: pids.count,
            unreadableProcessCount: unreadable,
            uptime: currentUptime()
        )
    }

    /// Seconds since boot, on the same monotonic base as process start times.
    public func currentUptime() -> Double {
        seconds(fromMachAbsolute: mach_absolute_time())
    }

    // MARK: - libproc

    private func listPIDs() -> [pid_t] {
        // Ask for the buffer size first, then over-allocate: processes can start
        // between the two calls, and a truncated list would silently drop them.
        let probeSize = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard probeSize > 0 else { return [] }
        let capacity = Int(probeSize) / MemoryLayout<pid_t>.size + 128
        var pids = [pid_t](repeating: 0, count: capacity)
        let written = proc_listpids(
            UInt32(PROC_ALL_PIDS), 0, &pids, Int32(capacity * MemoryLayout<pid_t>.size)
        )
        guard written > 0 else { return [] }
        let count = min(Int(written) / MemoryLayout<pid_t>.size, capacity)
        return Array(pids[0..<count])
    }

    private func rusage(_ pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        // `proc_pid_rusage` takes `rusage_info_t *`, which is `void **`. The
        // convention is to pass the address of the destination struct reinterpreted
        // as that type, so the kernel fills the struct itself. Passing the address
        // of a separate pointer variable instead compiles, returns 0, and silently
        // leaves the struct zeroed.
        let result = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info : nil
    }

    private func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let written = proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN))
        if written > 0 {
            let path = decodeCString(buffer)
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? nil : name
        }
        // Fall back to the 16-character kernel process name.
        var nameBuffer = [CChar](repeating: 0, count: 64)
        let nameLength = proc_name(pid, &nameBuffer, 64)
        guard nameLength > 0 else { return nil }
        let name = decodeCString(nameBuffer)
        return name.isEmpty ? nil : name
    }

    private func seconds(fromMachAbsolute value: UInt64) -> Double {
        timebase.seconds(fromMachAbsolute: value)
    }
}
