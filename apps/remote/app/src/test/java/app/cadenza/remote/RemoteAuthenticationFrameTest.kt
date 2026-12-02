package app.cadenza.remote

import app.cadenza.remote.model.authenticationProofFrame
import app.cadenza.remote.model.authenticationStartFrame
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class RemoteAuthenticationFrameTest {
    @Test
    fun challengeAuthenticationFramesNeverContainTheBearerToken() {
        val remoteId = "00000000-0000-4000-8000-000000000001"
        val start = authenticationStartFrame(remoteId)
        val proof = authenticationProofFrame("00000000-0000-4000-8000-000000000002", remoteId, 5, ByteArray(32))

        assertEquals("auth.start", start.getString("type"))
        assertEquals(remoteId, start.getJSONObject("auth_start").getString("remote_id"))
        assertEquals("auth.proof", proof.getString("type"))
        assertFalse(start.toString().contains("token"))
        assertFalse(proof.toString().contains("token"))
    }
}
