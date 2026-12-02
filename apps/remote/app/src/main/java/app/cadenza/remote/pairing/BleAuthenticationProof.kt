package app.cadenza.remote.pairing

import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.macs.HMac
import org.bouncycastle.crypto.params.KeyParameter
import java.nio.ByteBuffer
import java.nio.ByteOrder

internal object BleAuthenticationProof {
    private const val NONCE_BYTES = 32
    private val domain = "cadenza-auth-proof-v1\u0000".toByteArray(Charsets.UTF_8)

    fun create(
        token: String,
        remoteId: String,
        nonce: ByteArray,
        lastCreditSequence: Long,
    ): ByteArray {
        require(nonce.size == NONCE_BYTES)
        require(lastCreditSequence >= 0)
        val mac = HMac(SHA256Digest())
        mac.init(KeyParameter(token.toByteArray(Charsets.UTF_8)))
        val message = message(remoteId, nonce, lastCreditSequence)
        mac.update(message, 0, message.size)
        return ByteArray(mac.macSize).also { mac.doFinal(it, 0) }
    }

    private fun message(
        remoteId: String,
        nonce: ByteArray,
        lastCreditSequence: Long,
    ): ByteArray =
        ByteBuffer
            .allocate(domain.size + nonce.size + 1 + remoteId.toByteArray(Charsets.UTF_8).size + 1 + Long.SIZE_BYTES)
            .order(ByteOrder.BIG_ENDIAN)
            .put(domain)
            .put(nonce)
            .put(0)
            .put(remoteId.toByteArray(Charsets.UTF_8))
            .put(0)
            .putLong(lastCreditSequence)
            .array()
}
