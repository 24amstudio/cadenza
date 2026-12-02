import Testing

@testable import CadenzaHost

struct TransportMeshRouterTests {
    private let lan = PathSnapshot(wifiTier: .lan, wifiRttMs: 12, bleLinked: false, bleAvailable: true)

    @Test func wifiIsUsedAtOnceWhenNoBleLinkCarriesCommands() {
        var router = TransportMeshRouter()
        #expect(router.update(lan) == .lan)
    }

    @Test func aBleLinkKeepsCommandsUntilThreeFastProbesArrive() {
        var router = TransportMeshRouter()
        let bleOnly = PathSnapshot(wifiTier: nil, wifiRttMs: nil, bleLinked: true, bleAvailable: true)
        #expect(router.update(bleOnly) == .bleMesh)

        let fastWifi = PathSnapshot(wifiTier: .lan, wifiRttMs: 20, bleLinked: true, bleAvailable: true)
        #expect(router.update(fastWifi) == .bleMesh)
        #expect(router.update(fastWifi) == .bleMesh)
        #expect(router.update(fastWifi) == .lan)
    }

    @Test func aSlowProbeRestartsTheUpgradeCount() {
        var router = TransportMeshRouter()
        _ = router.update(PathSnapshot(wifiTier: nil, wifiRttMs: nil, bleLinked: true, bleAvailable: true))
        let fast = PathSnapshot(wifiTier: .hotspotOrIPv6, wifiRttMs: 15, bleLinked: true, bleAvailable: true)
        let slow = PathSnapshot(wifiTier: .hotspotOrIPv6, wifiRttMs: 90, bleLinked: true, bleAvailable: true)

        _ = router.update(fast)
        _ = router.update(fast)
        #expect(router.update(slow) == .bleMesh)
        _ = router.update(fast)
        _ = router.update(fast)
        #expect(router.update(fast) == .hotspotOrIPv6)
    }

    @Test func lostWifiFallsBackToBleThenAmbientThenUnreachable() {
        var router = TransportMeshRouter()
        _ = router.update(lan)
        #expect(
            router.update(PathSnapshot(wifiTier: nil, wifiRttMs: nil, bleLinked: true, bleAvailable: true)) == .bleMesh)
        #expect(
            router.update(PathSnapshot(wifiTier: nil, wifiRttMs: nil, bleLinked: false, bleAvailable: true)) == .ambient
        )
        #expect(
            router.update(PathSnapshot(wifiTier: nil, wifiRttMs: nil, bleLinked: false, bleAvailable: false))
                == .unreachable)
    }
}
