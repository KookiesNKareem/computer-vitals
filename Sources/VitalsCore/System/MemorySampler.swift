import Darwin
import Foundation

/// Page counts as `host_statistics64(HOST_VM_INFO64)` returns them, kept
/// separately so the arithmetic can be tested against recorded values.
public struct VMPageCounts: Equatable, Sendable {
    public let free: UInt64
    public let active: UInt64
    public let inactive: UInt64
    public let speculative: UInt64
    public let wired: UInt64
    public let compressor: UInt64
    public let purgeable: UInt64
    public let internalPages: UInt64
    public let externalPages: UInt64

    public init(
        free: UInt64,
        active: UInt64,
        inactive: UInt64,
        speculative: UInt64,
        wired: UInt64,
        compressor: UInt64,
        purgeable: UInt64,
        internalPages: UInt64,
        externalPages: UInt64
    ) {
        self.free = free
        self.active = active
        self.inactive = inactive
        self.speculative = speculative
        self.wired = wired
        self.compressor = compressor
        self.purgeable = purgeable
        self.internalPages = internalPages
        self.externalPages = externalPages
    }
}

public struct SwapUsage: Equatable, Sendable {
    public let total: ByteCount
    public let used: ByteCount

    public init(total: ByteCount, used: ByteCount) {
        self.total = total
        self.used = used
    }
}

/// Memory, swap, and pressure - all read directly from the kernel.
public struct MemorySampler: Sendable {
    public init() {}

    /// The host's real page size.
    ///
    /// It is 16384 on Apple Silicon and 4096 on Intel. Hard-coding 4096 would be a
    /// silent 4x error on every memory number in the product, so it is always read
    /// from the OS.
    public func readPageSize() -> Int {
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS, pageSize > 0 else {
            // Fall back to the runtime's own page size rather than a literal.
            return Int(sysconf(_SC_PAGESIZE))
        }
        return Int(pageSize)
    }

    public func readTotalMemory() -> ByteCount {
        ByteCount(SysctlReader.uint64("hw.memsize") ?? 0)
    }

    public func readPageCounts() -> VMPageCounts? {
        var stats = vm_statistics64()
        var count = UInt32(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return VMPageCounts(
            free: UInt64(stats.free_count),
            active: UInt64(stats.active_count),
            inactive: UInt64(stats.inactive_count),
            speculative: UInt64(stats.speculative_count),
            wired: UInt64(stats.wire_count),
            compressor: UInt64(stats.compressor_page_count),
            purgeable: UInt64(stats.purgeable_count),
            internalPages: UInt64(stats.internal_page_count),
            externalPages: UInt64(stats.external_page_count)
        )
    }

    public func readSwap() -> SwapUsage? {
        guard let usage = SysctlReader.value("vm.swapusage", as: xsw_usage.self) else { return nil }
        return SwapUsage(total: ByteCount(usage.xsu_total), used: ByteCount(usage.xsu_used))
    }

    /// The current pressure level.
    ///
    /// A `DispatchSource` memory-pressure source only fires on *change*, so it
    /// cannot answer "what is the level right now" at launch. This sysctl can, and
    /// the dispatch source is used alongside it to trigger an immediate re-read
    /// when the level moves.
    public func readPressure() -> MemoryPressure {
        guard let raw = SysctlReader.int32("kern.memorystatus_vm_pressure_level"),
              let level = MemoryPressure(rawValue: Int(raw))
        else {
            return .nominal
        }
        return level
    }

    /// Combines the raw reads into the presented value.
    ///
    /// "Used" is app memory + wired + compressed, which is what Activity Monitor
    /// calls Memory Used. "Available" is what the system can hand out without
    /// swapping. Pressure, not used percentage, is what decides whether this reads
    /// as a problem.
    public func usage(
        pageCounts: VMPageCounts,
        pageSize: Int,
        total: ByteCount,
        swap: SwapUsage?,
        pressure: MemoryPressure
    ) -> MemoryUsage {
        let bytes = { (pages: UInt64) in ByteCount(pages * UInt64(pageSize)) }
        // internal_page_count already excludes file-backed pages; purgeable memory
        // inside it is reclaimable on demand and Activity Monitor does not count it.
        let appPages = pageCounts.internalPages >= pageCounts.purgeable
            ? pageCounts.internalPages - pageCounts.purgeable
            : 0
        let appMemory = bytes(appPages)
        let wired = bytes(pageCounts.wired)
        let compressed = bytes(pageCounts.compressor)
        let available = bytes(
            pageCounts.free + pageCounts.inactive + pageCounts.speculative + pageCounts.purgeable
        )
        return MemoryUsage(
            total: total,
            used: appMemory + wired + compressed,
            appMemory: appMemory,
            wired: wired,
            compressed: compressed,
            available: available,
            pressure: pressure,
            swapUsed: swap?.used ?? .zero,
            swapTotal: swap?.total ?? .zero,
            pageSize: pageSize
        )
    }
}
