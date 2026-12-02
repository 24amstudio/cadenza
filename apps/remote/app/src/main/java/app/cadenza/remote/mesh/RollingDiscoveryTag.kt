package app.cadenza.remote.mesh

import java.nio.ByteBuffer

internal object RollingDiscoveryTag {
    const val EPOCH_SECONDS = 900L
    const val TAG_BYTES = 8
    const val FINGERPRINT_BYTES = 4

    fun epoch(unixSeconds: Long): Long = unixSeconds / EPOCH_SECONDS

    fun tag(
        discoveryKey: ByteArray,
        epoch: Long,
    ): ByteArray {
        val message = ByteBuffer.allocate(Long.SIZE_BYTES).putLong(epoch).array()
        return hmacSha256(discoveryKey, message).copyOf(TAG_BYTES)
    }

    fun matches(
        candidate: ByteArray,
        discoveryKey: ByteArray,
        unixSeconds: Long,
    ): Boolean {
        val current = epoch(unixSeconds)
        return listOf(current, current - 1).any { tag(discoveryKey, it).contentEquals(candidate) }
    }

    fun fingerprint(ed25519PublicKey: ByteArray): ByteArray = sha256(ed25519PublicKey).copyOf(FINGERPRINT_BYTES)
}
