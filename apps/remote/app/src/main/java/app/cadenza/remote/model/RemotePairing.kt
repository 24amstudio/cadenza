package app.cadenza.remote.model

import app.cadenza.remote.data.Wire
import app.cadenza.remote.data.nullableString
import app.cadenza.remote.pairing.PairingKeyExchange
import kotlinx.coroutines.flow.update
import org.json.JSONObject
import java.util.Base64

internal class PendingPairing(
    val exchange: PairingKeyExchange,
) {
    var derived: PairingKeyExchange.Derived? = null
}

internal fun RemoteModel.startKeyExchange(): PairingKeyExchange {
    val exchange = PairingKeyExchange.create()
    pendingPairing = PendingPairing(exchange)
    return exchange
}

internal fun RemoteModel.receivePairChallenge(frame: JSONObject) {
    val pending = pendingPairing ?: return
    val hostKey = Base64.getDecoder().decode(frame.getJSONObject("pair_challenge").getString("host_public_key"))
    val derived = pending.exchange.derive(hostKey)
    pending.derived = derived
    mutable.update { it.copy(pairingCode = derived.code) }
}

internal fun RemoteModel.confirmPairingCode() {
    val derived = pendingPairing?.derived ?: return
    val confirmation = Base64.getEncoder().encodeToString(PairingKeyExchange.remoteConfirmation(derived))
    mutable.update { it.copy(pairingCode = null) }
    connection?.send(Wire.frame("pair.confirm").put("pair_confirm", JSONObject().put("confirmation", confirmation)))
}

internal fun RemoteModel.cancelPairingCode() {
    pendingPairing = null
    mutable.update { it.copy(pairingCode = null) }
    connection?.disconnect()
}

internal fun RemoteModel.openSealedToken(value: JSONObject): String? {
    val sealed = value.nullableString("sealed_token") ?: return null
    val derived = checkNotNull(pendingPairing?.derived) { "Confirm the pairing code on this Remote first." }
    val token = PairingKeyExchange.openToken(Base64.getDecoder().decode(sealed), derived.sessionKey)
    pendingPairing = null
    return String(token, Charsets.UTF_8)
}
