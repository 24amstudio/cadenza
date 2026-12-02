package app.cadenza.remote.pairing

import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.macs.HMac
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import java.nio.ByteBuffer
import java.security.SecureRandom

internal class PairingKeyExchange private constructor(
    private val privateKey: X25519PrivateKeyParameters,
) {
    val publicKey: ByteArray = privateKey.generatePublicKey().encoded

    class Derived(
        val sessionKey: ByteArray,
        val discoveryKey: ByteArray,
        val transcript: ByteArray,
        val code: String,
    )

    fun derive(hostPublicKey: ByteArray): Derived {
        val secret = ByteArray(SHARED_SECRET_BYTES)
        X25519Agreement().apply { init(privateKey) }.calculateAgreement(
            X25519PublicKeyParameters(hostPublicKey, 0),
            secret,
            0,
        )
        val transcript = publicKey + hostPublicKey
        val salt = sha256(transcript)
        val sessionKey = hkdf(secret, salt, "cadenza-pair-v2 session", SESSION_KEY_BYTES)
        val discoveryKey = hkdf(secret, salt, "cadenza-pair-v2 discovery", DISCOVERY_KEY_BYTES)
        val codeBytes = hkdf(secret, salt, "cadenza-pair-v2 code", 4)
        val value = ByteBuffer.wrap(codeBytes).int.toLong() and 0xffffffffL
        return Derived(sessionKey, discoveryKey, transcript, "%06d".format(value % 1_000_000))
    }

    companion object {
        private const val SHARED_SECRET_BYTES = 32
        private const val SESSION_KEY_BYTES = 32
        private const val DISCOVERY_KEY_BYTES = 16
        private const val NONCE_BYTES = 12
        private const val TAG_BITS = 128

        fun create(): PairingKeyExchange = PairingKeyExchange(X25519PrivateKeyParameters(SecureRandom()))

        fun fromPrivateKey(bytes: ByteArray): PairingKeyExchange = PairingKeyExchange(X25519PrivateKeyParameters(bytes, 0))

        fun remoteConfirmation(derived: Derived): ByteArray {
            val input = derived.transcript + "remote".toByteArray(Charsets.UTF_8)
            val mac = HMac(SHA256Digest())
            mac.init(KeyParameter(derived.sessionKey))
            mac.update(input, 0, input.size)
            return ByteArray(mac.macSize).also { mac.doFinal(it, 0) }
        }

        fun openToken(
            sealed: ByteArray,
            sessionKey: ByteArray,
        ): ByteArray {
            val cipher = ChaCha20Poly1305()
            cipher.init(false, AEADParameters(KeyParameter(sessionKey), TAG_BITS, sealed.copyOfRange(0, NONCE_BYTES)))
            val ciphertext = sealed.copyOfRange(NONCE_BYTES, sealed.size)
            val output = ByteArray(cipher.getOutputSize(ciphertext.size))
            val written = cipher.processBytes(ciphertext, 0, ciphertext.size, output, 0)
            return output.copyOf(written + cipher.doFinal(output, written))
        }

        private fun sha256(input: ByteArray): ByteArray {
            val digest = SHA256Digest()
            digest.update(input, 0, input.size)
            return ByteArray(digest.digestSize).also { digest.doFinal(it, 0) }
        }

        private fun hkdf(
            secret: ByteArray,
            salt: ByteArray,
            info: String,
            length: Int,
        ): ByteArray {
            val generator = HKDFBytesGenerator(SHA256Digest())
            generator.init(HKDFParameters(secret, salt, info.toByteArray(Charsets.UTF_8)))
            return ByteArray(length).also { generator.generateBytes(it, 0, length) }
        }
    }
}
