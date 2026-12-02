enum MeshTier: Int, Equatable {
    case unreachable = 0
    case lan = 1
    case hotspotOrIPv6 = 2
    case bleMesh = 3
    case ambient = 4
}

struct PathSnapshot: Equatable {
    var wifiTier: MeshTier?
    var wifiRttMs: Double?
    var bleLinked: Bool
    var bleAvailable: Bool
}

struct TransportMeshRouter {
    static let upgradeRttLimitMs = 40.0
    static let requiredUpgradeProbes = 3

    private(set) var tier: MeshTier = .unreachable
    private var upgradeProbes = 0

    mutating func update(_ path: PathSnapshot) -> MeshTier {
        tier = nextTier(for: path)
        return tier
    }

    private mutating func nextTier(for path: PathSnapshot) -> MeshTier {
        guard let wifi = path.wifiTier, let rtt = path.wifiRttMs else {
            upgradeProbes = 0
            return fallbackTier(for: path)
        }
        guard tier == .bleMesh, path.bleLinked else {
            upgradeProbes = 0
            return wifi
        }
        upgradeProbes = rtt < Self.upgradeRttLimitMs ? upgradeProbes + 1 : 0
        return upgradeProbes >= Self.requiredUpgradeProbes ? wifi : .bleMesh
    }

    private func fallbackTier(for path: PathSnapshot) -> MeshTier {
        if path.bleLinked { return .bleMesh }
        return path.bleAvailable ? .ambient : .unreachable
    }
}
