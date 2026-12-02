package app.cadenza.remote.mesh

import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.json.JSONObject
import java.security.SecureRandom
import java.util.Base64

internal object WifiShare {
    private const val KEY_BYTES = 32
    private const val NONCE_BYTES = 12
    private const val TAG_BITS = 128
    private val info = "cadenza wifi share v1".toByteArray(Charsets.UTF_8)

    fun shareKey(discoveryKey: ByteArray): ByteArray {
        val generator = HKDFBytesGenerator(SHA256Digest())
        generator.init(HKDFParameters(discoveryKey, ByteArray(0), info))
        return ByteArray(KEY_BYTES).also { generator.generateBytes(it, 0, KEY_BYTES) }
    }

    fun sealPassphrase(
        passphrase: String,
        shareKey: ByteArray,
    ): String {
        val nonce = ByteArray(NONCE_BYTES).also { SecureRandom().nextBytes(it) }
        val plaintext = passphrase.toByteArray(Charsets.UTF_8)
        val cipher = ChaCha20Poly1305()
        cipher.init(true, AEADParameters(KeyParameter(shareKey), TAG_BITS, nonce))
        val ciphertext = ByteArray(cipher.getOutputSize(plaintext.size))
        val written = cipher.processBytes(plaintext, 0, plaintext.size, ciphertext, 0)
        val sealed = nonce + ciphertext.copyOf(written + cipher.doFinal(ciphertext, written))
        return Base64.getEncoder().encodeToString(sealed)
    }

    fun shareObject(
        ssid: String,
        bssid: String,
        securityType: String,
        sealedPassphrase: String,
        isHotspot: Boolean,
    ): JSONObject =
        JSONObject()
            .put("ssid", ssid)
            .put("bssid", bssid)
            .put("security_type", securityType)
            .put("sealed_passphrase", sealedPassphrase)
            .put("is_hotspot", isHotspot)
}
