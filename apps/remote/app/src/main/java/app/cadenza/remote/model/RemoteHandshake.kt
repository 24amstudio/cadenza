package app.cadenza.remote.model

import app.cadenza.remote.BuildConfig
import app.cadenza.remote.CadenzaApplication
import app.cadenza.remote.data.HostProfile
import app.cadenza.remote.data.PairingInvitation
import app.cadenza.remote.data.Wire
import app.cadenza.remote.pairing.PairingKeyExchange
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Base64

class RemoteHandshake(
    private val app: CadenzaApplication,
    private val dispatcher: CoroutineDispatcher,
    private val name: () -> String,
) {
    internal suspend fun frame(
        invite: PairingInvitation?,
        profile: HostProfile?,
        pin: String? = null,
        keyExchange: PairingKeyExchange? = null,
        secureAuthentication: Boolean = false,
    ): JSONObject =
        if (invite != null || pin != null) {
            val exchange = requireNotNull(keyExchange) { "Secure pairing is unavailable. Update Cadenza Remote." }
            val pair = JSONObject().put("name", name())
            if (pin != null) pair.put("pin", pin) else pair.put("secret", requireNotNull(invite).secret)
            pair.put("key_exchange", Base64.getEncoder().encodeToString(exchange.publicKey))
            Wire.frame("pair").put(
                "pair",
                pair.put("remote_version", BuildConfig.VERSION_NAME),
            )
        } else if (secureAuthentication) {
            val stored = requireNotNull(profile)
            authenticationStartFrame(stored.remoteId)
        } else {
            val stored = requireNotNull(profile)
            val credentials =
                withContext(dispatcher) {
                    val token =
                        requireNotNull(app.vault.read("host." + stored.hostId)) {
                            "Pairing credentials are unavailable. Pair again."
                        }
                    val auth =
                        JSONObject()
                            .put("remote_id", stored.remoteId)
                            .put("token", token)
                            .put("last_credit_sequence", app.database.cursor(stored.hostId))
                            .put("remote_version", BuildConfig.VERSION_NAME)
                            .put("remote_build", BuildConfig.VERSION_CODE)
                    if (app.settings.getString(TASTE_DIGEST_OPT_IN) == "true") {
                        auth.put(
                            "taste_digest",
                            tasteDigest(app.database.statistics(stored.hostId), app.library.load().songs),
                        )
                    }
                    auth
                }
            Wire.frame("hello").put("auth", credentials)
        }
}
