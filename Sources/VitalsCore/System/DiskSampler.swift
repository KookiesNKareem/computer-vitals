import Foundation

/// Free space on the volume the user actually writes to.
///
/// Replaces `df`. It also avoids `df`'s trap: on a modern macOS install `/` is a
/// sealed read-only snapshot and reads as almost entirely free, while the Data
/// volume that holds everything the user owns tells the truth. This queries the
/// Data volume directly and asks for *important usage* capacity, which is the space
/// the system will really let a user consume.
///
/// Disk is a weekly concern, not a "can I keep working right now" signal, so it is
/// sampled every five minutes and its full reading lives in the dormant diagnostics
/// view. It earns a row on the daily window only when free space drops below ten percent.
public struct DiskSampler: Sendable {
    /// Preferred first. `/System/Volumes/Data` is the writable volume on a sealed
    /// system; `/` is the fallback for older layouts.
    public static let candidatePaths = ["/System/Volumes/Data", "/"]

    private let paths: [String]

    public init(paths: [String] = DiskSampler.candidatePaths) {
        self.paths = paths
    }

    public func read() -> DiskCapacity? {
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [
                .volumeNameKey,
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
            ]),
                let total = values.volumeTotalCapacity,
                let available = values.volumeAvailableCapacityForImportantUsage,
                total > 0
            else { continue }
            return DiskCapacity(
                volumeName: values.volumeName ?? "Startup disk",
                total: ByteCount(Int64(total)),
                available: ByteCount(available)
            )
        }
        return nil
    }
}
