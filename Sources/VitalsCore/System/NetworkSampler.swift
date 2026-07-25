import Darwin
import Foundation
import SystemConfiguration

/// Cumulative interface byte counters, so throughput is a delta between ticks.
public struct InterfaceCounters: Equatable, Sendable {
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    /// Seconds since boot when these were read.
    public let uptime: Double

    public init(bytesIn: UInt64, bytesOut: UInt64, uptime: Double) {
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.uptime = uptime
    }
}

/// Network throughput on the primary interface.
///
/// Replaces `netstat -ib`. `getifaddrs` gives the counters and `SCDynamicStore`
/// names the primary interface and its router, so there is no guessing about which
/// of a dozen interfaces the user actually means.
public struct NetworkSampler: Sendable {
    public init() {}

    /// The interface macOS itself considers primary, plus its gateway.
    public func primaryInterface() -> (name: String, gateway: String?)? {
        guard let store = SCDynamicStoreCreate(nil, "ComputerVitals" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
                as? [String: Any],
              let name = global["PrimaryInterface"] as? String
        else {
            return nil
        }
        return (name, global["Router"] as? String)
    }

    public func readCounters(interface: String, uptime: Double) -> InterfaceCounters? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }

        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name) == interface,
                  entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.pointee.ifa_data
            else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            return InterfaceCounters(
                bytesIn: UInt64(counters.ifi_ibytes),
                bytesOut: UInt64(counters.ifi_obytes),
                uptime: uptime
            )
        }
        return nil
    }

    /// Nil when there is no previous sample to subtract, which is the case on the
    /// very first tick after launch. The view renders "measuring…" rather than
    /// 0 MB/s, because 0 MB/s is a claim and this is an absence.
    public func throughput(
        interface: String,
        gateway: String?,
        previous: InterfaceCounters?,
        current: InterfaceCounters
    ) -> NetworkThroughput? {
        guard let previous else { return nil }
        let elapsed = current.uptime - previous.uptime
        guard elapsed > 0 else { return nil }
        // Counters reset when an interface goes down and comes back. A negative delta
        // is not a rate, so wait for the next pair rather than render a wrong number.
        guard current.bytesIn >= previous.bytesIn, current.bytesOut >= previous.bytesOut else { return nil }
        return NetworkThroughput(
            interface: interface,
            bytesInPerSecond: Double(current.bytesIn - previous.bytesIn) / elapsed,
            bytesOutPerSecond: Double(current.bytesOut - previous.bytesOut) / elapsed,
            gateway: gateway
        )
    }
}
