package app.cadenza.remote.wifi

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiInfo

internal data class CurrentWifi(
    val ssid: String,
    val bssid: String,
)

internal object CurrentWifiProbe {
    private const val UNKNOWN_SSID = "<unknown ssid>"

    fun read(context: Context): CurrentWifi? {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val capabilities = manager.getNetworkCapabilities(manager.activeNetwork ?: return null) ?: return null
        if (!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return null
        val info = capabilities.transportInfo as? WifiInfo ?: return null
        val ssid = info.ssid.trim('"')
        if (ssid.isEmpty() || ssid == UNKNOWN_SSID) return null
        return CurrentWifi(ssid, info.bssid)
    }
}
