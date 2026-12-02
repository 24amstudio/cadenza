import Foundation

enum RemoteStatusSummary {
    static func line(name: String, status: SessionStatus?) -> String {
        [name, battery(status?.power) ?? "Battery unknown", link(status)].joined(separator: " · ")
    }

    static func hostLine(power: DevicePowerStatus?, thermal: String) -> String {
        var parts: [String] = []
        if let percent = power?.batteryPercent {
            parts.append(power?.charging == true ? "\(percent)% charging" : "\(percent)% battery")
        }
        parts.append("Thermal pressure \(thermalLabel(thermal))")
        return parts.joined(separator: " · ")
    }

    static func battery(_ power: DevicePowerStatus?) -> String? {
        guard let percent = power?.batteryPercent else { return nil }
        return power?.charging == true ? "\(percent)% charging" : "\(percent)%"
    }

    static func link(_ status: SessionStatus?) -> String {
        guard let path = status?.paths.first(where: { $0.state == "connected" }) else { return "Not connected" }
        return "\(quality(rttMs: path.rttMs, lossPercent: path.lossPercent)) · \(transportLabel(path.transport))"
    }

    static func quality(rttMs: Int64?, lossPercent: Double?) -> String {
        guard let rttMs else { return "Connected" }
        let loss = lossPercent ?? 0
        if rttMs >= 150 || loss >= 5 { return "Poor" }
        if rttMs >= 60 || loss >= 1 { return "Fair" }
        if rttMs >= 25 { return "Good" }
        return "Excellent"
    }

    static func transportLabel(_ transport: String) -> String {
        switch transport {
        case "lan": "Wi-Fi"
        case "ble": "Bluetooth"
        default: transport
        }
    }

    static func thermalLabel(_ level: String) -> String {
        switch level {
        case "fair": "Fair"
        case "serious": "Serious"
        case "critical": "Critical"
        default: "Nominal"
        }
    }
}
