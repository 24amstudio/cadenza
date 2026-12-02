package app.cadenza.remote.network

import org.json.JSONObject
import java.util.UUID

internal enum class HybridLeg {
    LAN,
    BLE,
}

internal data class HybridRoutedFrame(
    val leg: HybridLeg,
    val frame: JSONObject,
)

internal data class HybridOpenResult(
    val frames: List<HybridRoutedFrame>,
    val requestHandshake: Boolean,
)

internal class HybridFrameRouter(
    private val newRequestId: () -> String = { UUID.randomUUID().toString() },
) {
    private val readyLegs = mutableSetOf<HybridLeg>()
    private val authenticatedLegs = mutableSetOf<HybridLeg>()
    private val authenticationRequests = mutableMapOf<String, HybridLeg>()
    private val authenticationChallenges = mutableMapOf<String, HybridLeg>()
    private var authenticationStart: JSONObject? = null
    private var legacyHello: JSONObject? = null
    private var pendingPair: JSONObject? = null
    private var handshakeRequested = false

    @Synchronized
    fun opened(leg: HybridLeg): HybridOpenResult {
        readyLegs += leg
        val frames =
            when {
                authenticationStart != null -> listOf(authenticationStartFor(leg))
                leg == HybridLeg.LAN && pendingPair != null -> listOf(HybridRoutedFrame(leg, copy(pendingPair)))
                leg == HybridLeg.LAN && legacyHello != null -> listOf(HybridRoutedFrame(leg, copy(legacyHello)))
                else -> emptyList()
            }
        val requestHandshake =
            !handshakeRequested && authenticationStart == null && legacyHello == null && pendingPair == null
        handshakeRequested = true
        return HybridOpenResult(frames, requestHandshake)
    }

    @Synchronized
    fun closed(leg: HybridLeg) {
        readyLegs -= leg
        authenticatedLegs -= leg
        authenticationRequests.entries.removeAll { it.value == leg }
        authenticationChallenges.entries.removeAll { it.value == leg }
    }

    @Synchronized
    fun route(frame: JSONObject): List<HybridRoutedFrame> {
        return when (frame.optString("type")) {
            "pair" -> {
                clearAuthentication()
                legacyHello = null
                pendingPair = copy(frame)
                if (HybridLeg.LAN in readyLegs) listOf(HybridRoutedFrame(HybridLeg.LAN, copy(frame))) else emptyList()
            }
            "hello" -> {
                clearAuthentication()
                pendingPair = null
                legacyHello = copy(frame)
                if (HybridLeg.LAN in readyLegs) listOf(HybridRoutedFrame(HybridLeg.LAN, copy(frame))) else emptyList()
            }
            "auth.start" -> {
                clearAuthentication()
                legacyHello = null
                pendingPair = null
                authenticationStart = copy(frame)
                (readyLegs - authenticatedLegs).map(::authenticationStartFor)
            }
            "auth.proof" -> {
                val requestId = frame.optString("request_id")
                val leg = authenticationChallenges.remove(requestId) ?: return emptyList()
                if (leg !in readyLegs) emptyList() else listOf(HybridRoutedFrame(leg, copy(frame)))
            }
            else -> routeOnce(frame)
        }
    }

    @Synchronized
    fun acceptsChallenge(
        leg: HybridLeg,
        frame: JSONObject,
    ): Boolean {
        if (frame.optString("type") == "welcome") authenticatedLegs += leg
        if (frame.optString("type") != "auth.challenge") return true
        val requestId = frame.optString("request_id")
        if (authenticationRequests[requestId] != leg) return false
        authenticationRequests.remove(requestId)
        authenticationChallenges[requestId] = leg
        return true
    }

    @Synchronized
    fun sendFailed(routed: HybridRoutedFrame) {
        if (routed.frame.optString("type") == "auth.start") {
            val requestId = routed.frame.optString("request_id")
            if (authenticationRequests[requestId] == routed.leg) authenticationRequests.remove(requestId)
        }
    }

    @Synchronized
    fun sendAccepted(routed: HybridRoutedFrame) {
        if (routed.frame.optString("type") == "pair" && pendingPair?.toString() == routed.frame.toString()) {
            pendingPair = null
        }
    }

    private fun routeOnce(frame: JSONObject): List<HybridRoutedFrame> {
        val bulk = frame.optString("type") in BULK_FRAME_TYPES
        val preferred = if (bulk) HybridLeg.BLE else HybridLeg.LAN
        val fallback = if (bulk) HybridLeg.LAN else HybridLeg.BLE
        val leg =
            when {
                preferred in readyLegs -> preferred
                fallback in readyLegs -> fallback
                else -> return emptyList()
            }
        return listOf(HybridRoutedFrame(leg, frame))
    }

    private fun authenticationStartFor(leg: HybridLeg): HybridRoutedFrame {
        val requestId = newRequestId()
        check(requestId.isNotBlank() && requestId !in authenticationRequests && requestId !in authenticationChallenges)
        val frame = copy(requireNotNull(authenticationStart)).put("request_id", requestId)
        authenticationRequests[requestId] = leg
        return HybridRoutedFrame(leg, frame)
    }

    private fun clearAuthentication() {
        authenticationStart = null
        authenticationRequests.clear()
        authenticationChallenges.clear()
    }

    private fun copy(frame: JSONObject?): JSONObject = JSONObject(requireNotNull(frame).toString())
}

private val BULK_FRAME_TYPES = setOf("artwork.get", "lyrics.get", "search", "search.suggest", "song.prepare")
