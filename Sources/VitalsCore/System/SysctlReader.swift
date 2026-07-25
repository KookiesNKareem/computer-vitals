import Darwin
import Foundation

/// Thin, typed wrappers over `sysctlbyname`.
///
/// These replace shelling out to `sysctl`, `uptime`, and `vm_stat`. Every read is
/// a single syscall against a documented MIB name and needs no privilege.
enum SysctlReader {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return decodeCString(buffer)
    }

    static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func value<T>(_ name: String, as type: T.Type) -> T? {
        var size = MemoryLayout<T>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard sysctlbyname(name, raw, &size, nil, 0) == 0 else { return nil }
        return raw.load(as: T.self)
    }
}

/// Layout of `vm.loadavg`, which returns fixed-point averages plus the scale to
/// divide them by. The scale is read from the kernel rather than assumed.
struct LoadAverageRaw {
    var ldavg: (UInt32, UInt32, UInt32) = (0, 0, 0)
    var fscale: UInt = 0
}
