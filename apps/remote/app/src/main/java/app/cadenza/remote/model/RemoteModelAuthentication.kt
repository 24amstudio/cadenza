package app.cadenza.remote.model

import app.cadenza.remote.data.Wire
import app.cadenza.remote.data.nullableString
import app.cadenza.remote.pairing.BleAuthenticationProof
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Base64

internal fun authenticationStartFrame(remoteId: String): JSONObject =
    Wire.frame("auth.start").put("auth_start", JSONObject().put("remote_id", remoteId))

internal fun authenticationProofFrame(
    requestId: String,
    remoteId: String,
    lastCreditSequence: Long,
    proof: ByteArray,
): JSONObject =
    Wire
        .frame("auth.proof")
        .put("request_id", requestId)
        .put(
            "auth_proof",
            JSONObject()
                .put("remote_id", remoteId)
                .put("last_credit_sequence", lastCreditSequence)
                .put("proof", Base64.getEncoder().encodeToString(proof)),
        )

internal suspend fun RemoteModel.respondToAuthenticationChallenge(frame: JSONObject) {
    val challenge = frame.getJSONObject("auth_challenge")
    val requestId = frame.nullableString("request_id") ?: return
    val profile = mutable.value.profile ?: return
    val nonce = Base64.getDecoder().decode(challenge.getString("nonce"))
    require(nonce.size == 32) { "The Host sent an invalid authentication challenge." }
    val (sequence, proof) =
        withContext(ioDispatcher) {
            val token =
                requireNotNull(app.vault.read("host." + profile.hostId)) {
                    "Pairing credentials are unavailable. Pair again."
                }
            val sequence = app.database.cursor(profile.hostId)
            sequence to BleAuthenticationProof.create(token, profile.remoteId, nonce, sequence)
        }
    connection?.send(authenticationProofFrame(requestId, profile.remoteId, sequence, proof))
}
