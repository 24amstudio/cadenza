import Foundation

/// How much optional work Host may run. Each tier only sheds background and optional work. Transport controls, queue
/// commands, and Remote connections are never gated by a tier.
enum HostOperatingBudget: String, Sendable, Codable, Comparable {
    case unrestricted, balanced, constrained, survival

    private var rank: Int {
        switch self {
        case .unrestricted: 0
        case .balanced: 1
        case .constrained: 2
        case .survival: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

}

/// A thermal level, mirrored from `ProcessInfo` so the policy stays pure and testable.
enum HostThermalLevel: Sendable {
    case nominal, fair, serious, critical
}

enum HostSingPauseReason: String, Equatable, Sendable {
    case thermalPressure = "thermal_pressure"
    case lowPowerMode = "low_power_mode"
    case lowBattery = "low_battery"
}

struct HostPowerState: Equatable, Sendable {
    var thermal: HostThermalLevel
    var lowPowerMode: Bool
    var batteryPercent: Int? = nil
}

enum HostBudgetPolicy {
    static let minimumSingBatteryPercent = 15

    /// Thermal pressure sets the tier. Low Power Mode lifts an unrestricted tier to balanced, and never lowers a tier.
    static func budget(for state: HostPowerState) -> HostOperatingBudget {
        let thermal: HostOperatingBudget
        switch state.thermal {
        case .nominal: thermal = .unrestricted
        case .fair: thermal = .balanced
        case .serious: thermal = .constrained
        case .critical: thermal = .survival
        }
        return state.lowPowerMode ? max(thermal, .balanced) : thermal
    }

    static func singPauseReason(for state: HostPowerState) -> HostSingPauseReason? {
        switch state.thermal {
        case .serious, .critical: return .thermalPressure
        case .nominal, .fair: break
        }
        if state.lowPowerMode { return .lowPowerMode }
        if let batteryPercent = state.batteryPercent, batteryPercent < minimumSingBatteryPercent {
            return .lowBattery
        }
        return nil
    }
}
