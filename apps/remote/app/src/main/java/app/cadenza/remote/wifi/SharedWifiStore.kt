package app.cadenza.remote.wifi

import app.cadenza.remote.data.SecureVault
import org.json.JSONObject
import java.util.Base64

internal data class SharedWifi(
    val ssid: String,
    val bssid: String,
    val securityType: String,
    val passphrase: String,
)

internal class SharedWifiStore(
    private val vault: SecureVault,
) {
    fun save(network: SharedWifi) {
        val value =
            JSONObject()
                .put("ssid", network.ssid)
                .put("security_type", network.securityType)
                .put("passphrase", network.passphrase)
        vault.save(account(network.ssid, network.bssid), value.toString())
    }

    fun find(
        ssid: String,
        bssid: String,
    ): SharedWifi? {
        val stored = vault.read(account(ssid, bssid)) ?: return null
        val value = JSONObject(stored)
        return SharedWifi(ssid, bssid, value.getString("security_type"), value.getString("passphrase"))
    }

    private fun account(
        ssid: String,
        bssid: String,
    ): String = "wifi.$bssid." + Base64.getUrlEncoder().withoutPadding().encodeToString(ssid.toByteArray(Charsets.UTF_8))
}
