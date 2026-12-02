package app.cadenza.remote.model

import app.cadenza.remote.data.Wire
import app.cadenza.remote.mesh.WifiShare
import app.cadenza.remote.wifi.CurrentWifi
import app.cadenza.remote.wifi.CurrentWifiProbe
import app.cadenza.remote.wifi.SharedWifi
import app.cadenza.remote.wifi.SharedWifiStore
import java.util.Base64
import kotlinx.coroutines.flow.update

internal fun RemoteModel.offerWifiShare() {
    val current = CurrentWifiProbe.read(app) ?: return
    val saved = sharedWifiStore().find(current.ssid, current.bssid)
    if (saved != null) {
        sendWifiShare(saved)
    } else {
        mutable.update { it.copy(wifiSharePrompt = current.ssid) }
    }
}

internal fun RemoteModel.saveSharedWifi(
    current: CurrentWifi,
    passphrase: String,
) {
    val network = SharedWifi(current.ssid, current.bssid, securityType(passphrase), passphrase)
    sharedWifiStore().save(network)
    mutable.update { it.copy(wifiSharePrompt = null) }
    sendWifiShare(network)
}

internal fun RemoteModel.dismissWifiSharePrompt() {
    mutable.update { it.copy(wifiSharePrompt = null) }
}

internal fun RemoteModel.sendWifiShare(network: SharedWifi): Boolean {
    val profile = mutable.value.profile ?: return false
    val discovery = app.vault.read("discovery." + profile.hostId) ?: return false
    val key = WifiShare.shareKey(Base64.getDecoder().decode(discovery))
    val share =
        WifiShare.shareObject(
            ssid = network.ssid,
            bssid = network.bssid,
            securityType = network.securityType,
            sealedPassphrase = WifiShare.sealPassphrase(network.passphrase, key),
            isHotspot = false,
        )
    return connection?.send(Wire.frame("wifi.share").put("wifi_share", share)) == true
}

private fun RemoteModel.sharedWifiStore() = SharedWifiStore(app.vault)

private fun securityType(passphrase: String): String = if (passphrase.isEmpty()) "OPEN" else "WPA2"
