package app.cadenza.remote.mesh

import app.cadenza.remote.pairing.PairingKeyExchange
import org.json.JSONObject

internal data class HostReachability(
    val ipv4: String?,
    val ipv6LinkLocal: String?,
    val wsPort: Int,
    val ssidSha256: String?,
    val hostVersion: String,
    val isAsleep: Boolean,
) {
    companion object {
        fun open(
            sealed: ByteArray,
            sessionKey: ByteArray,
        ): HostReachability {
            val json = JSONObject(String(PairingKeyExchange.openToken(sealed, sessionKey), Charsets.UTF_8))
            return HostReachability(
                ipv4 = json.optStringOrNull("ipv4"),
                ipv6LinkLocal = json.optStringOrNull("ipv6LinkLocal"),
                wsPort = json.getInt("wsPort"),
                ssidSha256 = json.optStringOrNull("ssidSha256"),
                hostVersion = json.getString("hostVersion"),
                isAsleep = json.getBoolean("isAsleep"),
            )
        }

        private fun JSONObject.optStringOrNull(name: String): String? = if (isNull(name)) null else optString(name, "").ifEmpty { null }
    }
}
