package app.cadenza.remote.pairing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class BleAuthenticationProofTest {
    private val remoteId = "00000000-0000-4000-8000-000000000001"
    private val token = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    private val nonce = ByteArray(32) { it.toByte() }

    @Test
    fun proofMatchesTheHostVectorAndBindsIdentityNonceAndCreditCursor() {
        val proof = BleAuthenticationProof.create(token, remoteId, nonce, 42)

        assertEquals("f4a126310b26e9466549a9d717e6cbecf597f31be33e5611e9fd261ee2091487", hex(proof))
        assertNotEquals(hex(proof), token)
        assertNotEquals(hex(proof), hex(BleAuthenticationProof.create(token, remoteId, ByteArray(32) { 9 }, 42)))
        assertNotEquals(hex(proof), hex(BleAuthenticationProof.create(token, "$remoteId ", nonce, 42)))
        assertNotEquals(hex(proof), hex(BleAuthenticationProof.create(token, remoteId, nonce, 43)))
    }

    @Test
    fun invalidNonceAndSequenceAreRefused() {
        assertThrows(IllegalArgumentException::class.java) {
            BleAuthenticationProof.create(token, remoteId, ByteArray(31), 42)
        }
        assertThrows(IllegalArgumentException::class.java) {
            BleAuthenticationProof.create(token, remoteId, nonce, -1)
        }
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }
}
