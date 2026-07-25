import Foundation

/// A count of bytes, kept as an integer so arithmetic across samples is exact.
///
/// Everything memory-shaped in this app is a *physical footprint* - live memory
/// in use right now, the number Activity Monitor shows in its Memory column.
/// It is never a disk size, an install size, a lifetime total, or virtual
/// address space.
public struct ByteCount: Hashable, Sendable, Comparable, AdditiveArithmetic {
    public var bytes: Int64

    public init(_ bytes: Int64) { self.bytes = bytes }
    public init(_ bytes: UInt64) { self.bytes = Int64(clamping: bytes) }

    public static let zero = ByteCount(Int64(0))

    public static func megabytes(_ value: Double) -> ByteCount {
        ByteCount(Int64(value * 1_048_576))
    }

    public static func gigabytes(_ value: Double) -> ByteCount {
        ByteCount(Int64(value * 1_073_741_824))
    }

    public static func < (lhs: ByteCount, rhs: ByteCount) -> Bool { lhs.bytes < rhs.bytes }
    public static func + (lhs: ByteCount, rhs: ByteCount) -> ByteCount { ByteCount(lhs.bytes + rhs.bytes) }
    public static func - (lhs: ByteCount, rhs: ByteCount) -> ByteCount { ByteCount(lhs.bytes - rhs.bytes) }

    public var megabytes: Double { Double(bytes) / 1_048_576 }
    public var gigabytes: Double { Double(bytes) / 1_073_741_824 }

    /// Fraction of `total`, or nil when there is nothing to divide by.
    public func fraction(of total: ByteCount) -> Double? {
        guard total.bytes > 0 else { return nil }
        return Double(bytes) / Double(total.bytes)
    }
}

extension ByteCount: CustomStringConvertible {
    /// Binary units, matching how Activity Monitor and `top` report memory.
    ///
    /// Values below a gigabyte read in MB with no decimal, because a decimal
    /// place on a number that moves every two seconds is noise. Above a
    /// gigabyte they read in GB with two significant decimals so a growing
    /// footprint is still visibly growing.
    public var description: String { formatted() }

    public func formatted() -> String {
        let abs = Swift.abs(bytes)
        if abs < 1024 {
            return "\(bytes) B"
        }
        if abs < 1_048_576 {
            return String(format: "%.0f KB", Double(bytes) / 1024)
        }
        if abs < 1_073_741_824 {
            return String(format: "%.0f MB", megabytes)
        }
        return String(format: "%.2f GB", gigabytes)
    }

    /// Signed form used for growth deltas, so "+780 MB" reads as movement.
    public func formattedSigned() -> String {
        bytes > 0 ? "+" + formatted() : formatted()
    }
}
