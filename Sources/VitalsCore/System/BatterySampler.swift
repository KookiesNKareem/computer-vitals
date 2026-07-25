import Foundation
import IOKit
import IOKit.ps

/// Battery charge, state, time estimate, cycle count, and health.
///
/// Replaces parsing `pmset -g batt` and `ioreg -r -c AppleSmartBattery`. The values
/// arrive structured, so there is no text to parse and no "(no estimate)" edge case
/// to special-case.
///
/// The battery service also exposes a `Temperature` key. It is deliberately not
/// read: no thermal metric exists anywhere in this product.
public struct BatterySampler: Sendable {
    public init() {}

    /// Nil on a machine with no battery. Absent, never a zero reading.
    public func read() -> BatteryState? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return nil
        }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
                as? [String: Any]
            else { continue }
            guard description[kIOPSTypeKey as String] as? String == kIOPSInternalBatteryType,
                  description[kIOPSIsPresentKey as String] as? Bool ?? false
            else { continue }

            let current = description[kIOPSCurrentCapacityKey as String] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey as String] as? Int ?? 100
            let percent = maximum > 0 ? Int((Double(current) / Double(maximum) * 100).rounded()) : 0
            let isCharging = description[kIOPSIsChargingKey as String] as? Bool ?? false
            let onAC = description[kIOPSPowerSourceStateKey as String] as? String == kIOPSACPowerValue

            // macOS reports 0 or -1 while it is still working out an estimate. Both
            // mean "no estimate yet" and must never render as 0:00 remaining.
            let rawEstimate = isCharging
                ? description[kIOPSTimeToFullChargeKey as String] as? Int
                : description[kIOPSTimeToEmptyKey as String] as? Int
            let minutesRemaining = (rawEstimate ?? -1) > 0 ? rawEstimate : nil

            let health = readHealth()
            return BatteryState(
                percent: percent,
                isCharging: isCharging,
                powerSource: onAC ? .acPower : .battery,
                secondsRemaining: minutesRemaining.map { $0 * 60 },
                cycleCount: health.cycleCount,
                healthPercent: health.healthPercent
            )
        }
        return nil
    }

    /// Cycle count and maximum-capacity-against-design from the battery service.
    private func readHealth() -> (cycleCount: Int?, healthPercent: Int?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any]
        else {
            return (nil, nil)
        }

        let cycleCount = properties["CycleCount"] as? Int
        let design = properties["DesignCapacity"] as? Int
        // `AppleRawMaxCapacity` is the measured full-charge capacity. `MaxCapacity`
        // reads 100 on Apple Silicon because it is already a percentage, so using it
        // here would report every battery as perfect.
        let rawMax = properties["AppleRawMaxCapacity"] as? Int ?? properties["NominalChargeCapacity"] as? Int
        var healthPercent: Int?
        if let design, let rawMax, design > 0 {
            healthPercent = min(100, Int((Double(rawMax) / Double(design) * 100).rounded()))
        }
        return (cycleCount, healthPercent)
    }
}
