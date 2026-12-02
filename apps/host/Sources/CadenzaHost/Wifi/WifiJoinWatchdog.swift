import Foundation

enum WifiJoinDecision: Equatable {
    case waiting
    case joined
    case rollBack
}

struct WifiJoinWatchdog {
    static let defaultLeaseDeadline = Duration.seconds(12)

    let leaseDeadline: Duration

    init(leaseDeadline: Duration = Self.defaultLeaseDeadline) {
        self.leaseDeadline = leaseDeadline
    }

    func decide(elapsed: Duration, joinedWithLease: Bool) -> WifiJoinDecision {
        if joinedWithLease { return .joined }
        return elapsed >= leaseDeadline ? .rollBack : .waiting
    }
}
