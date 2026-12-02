package app.cadenza.remote.network

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HybridFrameRouterTest {
    @Test
    fun authenticationStartIsSentSeparatelyToEachReadyLegWithoutAToken() {
        val router =
            router(
                "00000000-0000-4000-8000-000000000010",
                "00000000-0000-4000-8000-000000000011",
            )
        router.opened(HybridLeg.LAN)

        val lanStart = router.route(authenticationStart()).single()
        val bleOpen = router.opened(HybridLeg.BLE)
        val routed = listOf(lanStart) + bleOpen.frames

        assertEquals(setOf(HybridLeg.LAN, HybridLeg.BLE), routed.map { it.leg }.toSet())
        assertFalse(bleOpen.requestHandshake)
        assertEquals(
            setOf(
                "00000000-0000-4000-8000-000000000010",
                "00000000-0000-4000-8000-000000000011",
            ),
            routed.map { it.frame.getString("request_id") }.toSet(),
        )
        routed.forEach { frame ->
            assertEquals("auth.start", frame.frame.getString("type"))
            assertEquals(REMOTE_ID, frame.frame.getJSONObject("auth_start").getString("remote_id"))
            assertFalse(frame.frame.toString().contains("token"))
        }
    }

    @Test
    fun challengeAndProofRemainOnTheLegThatStartedAuthentication() {
        val router =
            router(
                "00000000-0000-4000-8000-000000000012",
                "00000000-0000-4000-8000-000000000013",
            )
        router.opened(HybridLeg.LAN)
        router.opened(HybridLeg.BLE)
        val starts = router.route(authenticationStart()).associateBy { it.leg }
        val lanChallenge = challenge(starts.getValue(HybridLeg.LAN).frame.getString("request_id"))
        val bleChallenge = challenge(starts.getValue(HybridLeg.BLE).frame.getString("request_id"))

        assertFalse(router.acceptsChallenge(HybridLeg.BLE, lanChallenge))
        assertTrue(router.acceptsChallenge(HybridLeg.LAN, lanChallenge))
        assertFalse(router.acceptsChallenge(HybridLeg.LAN, lanChallenge))
        assertEquals(HybridLeg.LAN, router.route(proof(lanChallenge)).single().leg)
        assertTrue(router.route(proof(lanChallenge)).isEmpty())

        assertTrue(router.acceptsChallenge(HybridLeg.BLE, bleChallenge))
        assertEquals(HybridLeg.BLE, router.route(proof(bleChallenge)).single().leg)
    }

    @Test
    fun reconnectStartsANewAuthenticationAndInvalidatesTheOldChallenge() {
        val router =
            router(
                "00000000-0000-4000-8000-000000000014",
                "00000000-0000-4000-8000-000000000015",
            )
        router.opened(HybridLeg.BLE)
        val firstStart = router.route(authenticationStart()).single().frame
        val oldChallenge = challenge(firstStart.getString("request_id"))
        assertTrue(router.acceptsChallenge(HybridLeg.BLE, oldChallenge))

        router.closed(HybridLeg.BLE)
        assertTrue(router.route(proof(oldChallenge)).isEmpty())
        val reopened = router.opened(HybridLeg.BLE)

        assertFalse(reopened.requestHandshake)
        assertEquals(1, reopened.frames.size)
        val nextStart = reopened.frames.single().frame
        assertEquals("auth.start", nextStart.getString("type"))
        assertFalse(firstStart.getString("request_id") == nextStart.getString("request_id"))
        assertFalse(router.acceptsChallenge(HybridLeg.BLE, oldChallenge))
        val nextChallenge = challenge(nextStart.getString("request_id"))
        assertTrue(router.acceptsChallenge(HybridLeg.BLE, nextChallenge))
        assertEquals(HybridLeg.BLE, router.route(proof(nextChallenge)).single().leg)
    }

    @Test
    fun legacyHelloStaysOnLanAndIsNotReplayedAfterSecureAuthenticationStarts() {
        val router =
            router(
                "00000000-0000-4000-8000-000000000016",
                "00000000-0000-4000-8000-000000000017",
                "00000000-0000-4000-8000-000000000018",
            )
        router.opened(HybridLeg.LAN)
        router.opened(HybridLeg.BLE)
        val hello = JSONObject().put("type", "hello").put("auth", JSONObject().put("token", "secret-token"))

        val helloRoutes = router.route(hello)
        assertEquals(listOf(HybridLeg.LAN), helloRoutes.map { it.leg })
        assertTrue(
            helloRoutes
                .single()
                .frame
                .toString()
                .contains("secret-token"),
        )

        val authRoutes = router.route(authenticationStart())
        assertEquals(setOf(HybridLeg.LAN, HybridLeg.BLE), authRoutes.map { it.leg }.toSet())
        router.closed(HybridLeg.LAN)
        val reopened = router.opened(HybridLeg.LAN)

        assertEquals(listOf("auth.start"), reopened.frames.map { it.frame.getString("type") })
        assertFalse(
            reopened.frames
                .single()
                .frame
                .toString()
                .contains("secret-token"),
        )
        assertFalse(reopened.requestHandshake)
    }

    @Test
    fun pairingWelcomeDoesNotRestartAuthenticationOnThePairedLeg() {
        val router = router("00000000-0000-4000-8000-000000000016")
        router.opened(HybridLeg.LAN)
        router.opened(HybridLeg.BLE)
        router.route(JSONObject().put("type", "pair"))
        router.acceptsChallenge(HybridLeg.LAN, JSONObject().put("type", "welcome"))

        val routes = router.route(authenticationStart())

        assertEquals(listOf(HybridLeg.BLE), routes.map { it.leg })
    }

    @Test
    fun ordinaryCommandsAreSentOnceAndNotReplayedOnReconnect() {
        val router = router("unused")
        router.opened(HybridLeg.LAN)
        router.opened(HybridLeg.BLE)
        val command = JSONObject().put("type", "command").put("command_id", "mutation-1")

        val firstSend = router.route(command)
        assertEquals(1, firstSend.size)
        assertEquals("mutation-1", firstSend.single().frame.getString("command_id"))
        assertEquals(HybridLeg.LAN, firstSend.single().leg)

        router.closed(HybridLeg.LAN)
        val reopened = router.opened(HybridLeg.LAN)
        assertTrue(reopened.frames.isEmpty())
        assertFalse(reopened.requestHandshake)
    }

    private fun router(vararg requestIds: String): HybridFrameRouter {
        val ids = requestIds.iterator()
        return HybridFrameRouter { ids.next() }
    }

    private fun authenticationStart() =
        JSONObject()
            .put("type", "auth.start")
            .put("request_id", "caller-auth")
            .put("auth_start", JSONObject().put("remote_id", REMOTE_ID))

    private fun challenge(requestId: String) = JSONObject().put("type", "auth.challenge").put("request_id", requestId)

    private fun proof(challenge: JSONObject) = JSONObject().put("type", "auth.proof").put("request_id", challenge.getString("request_id"))

    private companion object {
        const val REMOTE_ID = "00000000-0000-4000-8000-000000000001"
    }
}
