package app.cadenza.remote.mesh

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.MessageDigest

class RollingDiscoveryTagTest {
    private val discoveryKey = ByteArray(16) { 7 }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it) }

    @Test
    fun fixedKeyAndEpochMatchTheSwiftHost() {
        assertEquals("5b19c46525080a86", hex(RollingDiscoveryTag.tag(discoveryKey, 1_996_134)))
    }

    @Test
    fun aRemoteRecognisesTheCurrentAndPreviousEpochOnly() {
        val unixSeconds = 1_796_134_800L
        val epoch = RollingDiscoveryTag.epoch(unixSeconds)

        assertTrue(RollingDiscoveryTag.matches(RollingDiscoveryTag.tag(discoveryKey, epoch), discoveryKey, unixSeconds))
        assertTrue(RollingDiscoveryTag.matches(RollingDiscoveryTag.tag(discoveryKey, epoch - 1), discoveryKey, unixSeconds))
        assertFalse(RollingDiscoveryTag.matches(RollingDiscoveryTag.tag(discoveryKey, epoch - 2), discoveryKey, unixSeconds))
    }

    @Test
    fun fingerprintIsTheFirstFourBytesOfTheSha256OfTheKey() {
        val key = ByteArray(32) { 3 }
        val expected = MessageDigest.getInstance("SHA-256").digest(key).copyOf(4)

        assertArrayEquals(expected, RollingDiscoveryTag.fingerprint(key))
    }
}
