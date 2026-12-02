package app.cadenza.remote.mesh

import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.macs.HMac
import org.bouncycastle.crypto.params.KeyParameter

internal fun sha256(input: ByteArray): ByteArray {
    val digest = SHA256Digest()
    digest.update(input, 0, input.size)
    return ByteArray(digest.digestSize).also { digest.doFinal(it, 0) }
}

internal fun hmacSha256(
    key: ByteArray,
    input: ByteArray,
): ByteArray {
    val mac = HMac(SHA256Digest())
    mac.init(KeyParameter(key))
    mac.update(input, 0, input.size)
    return ByteArray(mac.macSize).also { mac.doFinal(it, 0) }
}
