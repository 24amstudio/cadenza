import Foundation
import IOKit.ps
import Observation

/// Keeps `budget` current from thermal and Low Power Mode change notifications. It reads the state once when started,
/// then only when the system reports a change. Nothing polls.
@Observable
@MainActor
final class HostEnergyMonitor {
    private(set) var budget: HostOperatingBudget
    private(set) var singPauseReason: HostSingPauseReason?
    @ObservationIgnored var onChange: ((HostOperatingBudget) -> Void)?
    @ObservationIgnored var onThermalChange: ((HostThermalLevel) -> Void)?
    @ObservationIgnored var onSingPauseReasonChange: ((HostSingPauseReason?) -> Void)?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var thermal: HostThermalLevel
    @ObservationIgnored private var powerSource: CFRunLoopSource?

    init() {
        let state = Self.currentState()
        budget = HostBudgetPolicy.budget(for: state)
        thermal = state.thermal
        singPauseReason = HostBudgetPolicy.singPauseReason(for: state)
    }

    func start() {
        stop()
        refresh()
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
            center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
        ]
        powerSource = IOPSNotificationCreateRunLoopSource(
            Self.powerSourceChanged, Unmanaged.passUnretained(self).toOpaque()
        )?.takeRetainedValue()
        if let powerSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
        }
    }

    func stop() {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
        tokens = []
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes)
            CFRunLoopSourceInvalidate(powerSource)
            self.powerSource = nil
        }
    }

    private func refresh() {
        let state = Self.currentState()
        if state.thermal != thermal {
            thermal = state.thermal
            onThermalChange?(state.thermal)
        }
        let next = HostBudgetPolicy.budget(for: state)
        if next != budget {
            budget = next
            onChange?(next)
        }
        let nextPauseReason = HostBudgetPolicy.singPauseReason(for: state)
        guard nextPauseReason != singPauseReason else { return }
        singPauseReason = nextPauseReason
        onSingPauseReasonChange?(nextPauseReason)
    }

    private static func currentState() -> HostPowerState {
        let info = ProcessInfo.processInfo
        return HostPowerState(
            thermal: HostThermalLevel(info.thermalState),
            lowPowerMode: info.isLowPowerModeEnabled,
            batteryPercent: HostPowerReader.status()?.batteryPercent)
    }

    private static let powerSourceChanged: IOPowerSourceCallbackType = { context in
        guard let context else { return }
        let monitor = Unmanaged<HostEnergyMonitor>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async { [weak monitor] in monitor?.refresh() }
    }
}

extension HostThermalLevel {
    /// An unknown future level is treated as critical, so an unrecognised system state sheds the most work.
    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .critical
        }
    }
}
