package app.cadenza.remote.mesh

import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HostReachabilityTest {
    @Test
    fun openReadsTheSealedPayloadTheHostSends() {
        val sessionKey = ByteArray(32) { 5 }
        val nonce = ByteArray(12) { 2 }
        val plaintext =
            """{"ipv4":"192.168.1.42","ipv6LinkLocal":null,"wsPort":8765,"ssidSha256":"ab12","hostVersion":"0.5.0","isAsleep":false}"""
                .toByteArray(Charsets.UTF_8)
        val cipher = ChaCha20Poly1305()
        cipher.init(true, AEADParameters(KeyParameter(sessionKey), 128, nonce))
        val ciphertext = ByteArray(cipher.getOutputSize(plaintext.size))
        val written = cipher.processBytes(plaintext, 0, plaintext.size, ciphertext, 0)
        val sealed = nonce + ciphertext.copyOf(written + cipher.doFinal(ciphertext, written))

        val reachability = HostReachability.open(sealed, sessionKey)

        assertEquals("192.168.1.42", reachability.ipv4)
        assertNull(reachability.ipv6LinkLocal)
        assertEquals(8765, reachability.wsPort)
        assertEquals("0.5.0", reachability.hostVersion)
    }
}
