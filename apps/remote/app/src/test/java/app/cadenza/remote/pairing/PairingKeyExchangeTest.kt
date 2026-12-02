package app.cadenza.remote.pairing

import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class PairingKeyExchangeTest {
    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    @Test
    fun fixedKeysDeriveTheSameCodeSessionAndConfirmationAsTheHost() {
        val remote = PairingKeyExchange.fromPrivateKey(ByteArray(32) { 1 })
        val host = PairingKeyExchange.fromPrivateKey(ByteArray(32) { 2 })

        assertEquals("a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209", hex(remote.publicKey))
        assertEquals("ce8d3ad1ccb633ec7b70c17814a5c76ecd029685050d344745ba05870e587d59", hex(host.publicKey))

        val derived = remote.derive(host.publicKey)

        assertEquals("502163", derived.code)
        assertEquals("78c40353175d7ccc560b333c55aa2a0c", hex(derived.discoveryKey))
        assertEquals("e2d40f12dff69be8a93e7ecfd7cf37383c700cea1d5b5f56c93b39703bf5a69d", hex(derived.sessionKey))
        assertEquals(
            "c5cf62ea07e0348992be5df261b083f769a3c1e6b554fde9ed249b4da05ee623",
            hex(PairingKeyExchange.remoteConfirmation(derived)),
        )
    }

    @Test
    fun anInterposedHostKeyGivesADifferentSession() {
        val remote = PairingKeyExchange.fromPrivateKey(ByteArray(32) { 1 })
        val host = PairingKeyExchange.fromPrivateKey(ByteArray(32) { 2 })
        val interloper = PairingKeyExchange.fromPrivateKey(ByteArray(32) { 3 })

        assertNotEquals(
            hex(remote.derive(host.publicKey).sessionKey),
            hex(remote.derive(interloper.publicKey).sessionKey),
        )
    }

    @Test
    fun openTokenDecryptsATokenSealedInTheHostsFormat() {
        val sessionKey = ByteArray(32) { 9 }
        val nonce = ByteArray(12) { 4 }
        val plaintext = "device-token".toByteArray(Charsets.UTF_8)
        val cipher = ChaCha20Poly1305()
        cipher.init(true, AEADParameters(KeyParameter(sessionKey), 128, nonce))
        val ciphertext = ByteArray(cipher.getOutputSize(plaintext.size))
        val written = cipher.processBytes(plaintext, 0, plaintext.size, ciphertext, 0)
        val sealed = nonce + ciphertext.copyOf(written + cipher.doFinal(ciphertext, written))

        assertArrayEquals("device-token".toByteArray(Charsets.UTF_8), PairingKeyExchange.openToken(sealed, sessionKey))
    }
}
