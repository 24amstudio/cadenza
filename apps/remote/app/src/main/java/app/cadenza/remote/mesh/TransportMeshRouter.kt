package app.cadenza.remote.mesh

internal enum class MeshTier {
    Unreachable,
    Lan,
    HotspotOrIPv6,
    BleMesh,
    Ambient,
}

internal data class PathSnapshot(
    val wifiTier: MeshTier?,
    val wifiRttMs: Double?,
    val bleLinked: Boolean,
    val bleAvailable: Boolean,
)

internal class TransportMeshRouter {
    var tier: MeshTier = MeshTier.Unreachable
        private set

    private var upgradeProbes = 0

    fun update(path: PathSnapshot): MeshTier {
        tier = nextTier(path)
        return tier
    }

    private fun nextTier(path: PathSnapshot): MeshTier {
        val wifi = path.wifiTier
        val rtt = path.wifiRttMs
        if (wifi == null || rtt == null) {
            upgradeProbes = 0
            return fallbackTier(path)
        }
        if (tier != MeshTier.BleMesh || !path.bleLinked) {
            upgradeProbes = 0
            return wifi
        }
        upgradeProbes = if (rtt < UPGRADE_RTT_LIMIT_MS) upgradeProbes + 1 else 0
        return if (upgradeProbes >= REQUIRED_UPGRADE_PROBES) wifi else MeshTier.BleMesh
    }

    private fun fallbackTier(path: PathSnapshot): MeshTier =
        when {
            path.bleLinked -> MeshTier.BleMesh
            path.bleAvailable -> MeshTier.Ambient
            else -> MeshTier.Unreachable
        }

    companion object {
        const val UPGRADE_RTT_LIMIT_MS = 40.0
        const val REQUIRED_UPGRADE_PROBES = 3
    }
}
