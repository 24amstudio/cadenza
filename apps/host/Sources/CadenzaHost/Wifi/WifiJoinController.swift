import Foundation

enum WifiJoinOutcome: Equatable, Sendable {
    case joined
    case rolledBack(previous: String?)
}

struct WifiJoinController: Sendable {
    static let pollInterval = Duration.milliseconds(500)

    let wifi: any WifiInterface
    let watchdog: WifiJoinWatchdog
    let pollInterval: Duration

    init(
        wifi: any WifiInterface,
        watchdog: WifiJoinWatchdog = WifiJoinWatchdog(),
        pollInterval: Duration = Self.pollInterval
    ) {
        self.wifi = wifi
        self.watchdog = watchdog
        self.pollInterval = pollInterval
    }

    func join(_ credential: WifiCredential) async throws -> WifiJoinOutcome {
        let previous = wifi.currentNetworkName()
        try wifi.associate(ssid: credential.ssid, passphrase: credential.passphrase)
        let started = ContinuousClock.now
        while true {
            let joined = wifi.currentNetworkName() == credential.ssid && wifi.hasIPv4Lease()
            switch watchdog.decide(elapsed: started.duration(to: .now), joinedWithLease: joined) {
            case .joined:
                return .joined
            case .rollBack:
                if let previous { try? wifi.associate(ssid: previous, passphrase: nil) }
                return .rolledBack(previous: previous)
            case .waiting:
                try await Task.sleep(for: pollInterval)
            }
        }
    }
}
