import Foundation
import IOKit.ps

enum HostPowerReader {
    static func status() -> DevicePowerStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            let raw = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
            guard let description = raw as? [String: Any], let status = parse(description) else { continue }
            return status
        }
        return nil
    }

    static func parse(_ description: [String: Any]) -> DevicePowerStatus? {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let current = description[kIOPSCurrentCapacityKey] as? Int,
            let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
        else { return nil }
        let onExternalPower = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        return DevicePowerStatus(
            batteryPercent: min(100, max(0, current * 100 / maximum)),
            charging: description[kIOPSIsChargingKey] as? Bool,
            source: onExternalPower ? "ac" : "battery")
    }
}

extension HostThermalLevel {
    var wireName: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        }
    }
}
