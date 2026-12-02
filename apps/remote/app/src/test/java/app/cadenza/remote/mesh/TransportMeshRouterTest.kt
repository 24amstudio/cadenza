package app.cadenza.remote.mesh

import org.junit.Assert.assertEquals
import org.junit.Test

class TransportMeshRouterTest {
    private val lan = PathSnapshot(MeshTier.Lan, 12.0, bleLinked = false, bleAvailable = true)
    private val bleOnly = PathSnapshot(null, null, bleLinked = true, bleAvailable = true)

    @Test
    fun wifiIsUsedAtOnceWhenNoBleLinkCarriesCommands() {
        assertEquals(MeshTier.Lan, TransportMeshRouter().update(lan))
    }

    @Test
    fun aBleLinkKeepsCommandsUntilThreeFastProbesArrive() {
        val router = TransportMeshRouter()
        assertEquals(MeshTier.BleMesh, router.update(bleOnly))

        val fastWifi = PathSnapshot(MeshTier.Lan, 20.0, bleLinked = true, bleAvailable = true)
        assertEquals(MeshTier.BleMesh, router.update(fastWifi))
        assertEquals(MeshTier.BleMesh, router.update(fastWifi))
        assertEquals(MeshTier.Lan, router.update(fastWifi))
    }

    @Test
    fun aSlowProbeRestartsTheUpgradeCount() {
        val router = TransportMeshRouter()
        router.update(bleOnly)
        val fast = PathSnapshot(MeshTier.HotspotOrIPv6, 15.0, bleLinked = true, bleAvailable = true)
        val slow = PathSnapshot(MeshTier.HotspotOrIPv6, 90.0, bleLinked = true, bleAvailable = true)

        router.update(fast)
        router.update(fast)
        assertEquals(MeshTier.BleMesh, router.update(slow))
        router.update(fast)
        router.update(fast)
        assertEquals(MeshTier.HotspotOrIPv6, router.update(fast))
    }

    @Test
    fun lostWifiFallsBackToBleThenAmbientThenUnreachable() {
        val router = TransportMeshRouter()
        router.update(lan)
        assertEquals(MeshTier.BleMesh, router.update(bleOnly))
        assertEquals(MeshTier.Ambient, router.update(PathSnapshot(null, null, false, true)))
        assertEquals(MeshTier.Unreachable, router.update(PathSnapshot(null, null, false, false)))
    }
}
