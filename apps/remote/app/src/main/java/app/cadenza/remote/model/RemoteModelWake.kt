package app.cadenza.remote.model

import androidx.lifecycle.viewModelScope
import app.cadenza.remote.network.WakeOnLan
import kotlinx.coroutines.launch

internal fun RemoteModel.wakeHost() {
    val profile = mutable.value.profile ?: return
    val mac = preferences.getString("host_mac." + profile.hostId)?.takeIf(WakeOnLan::isValidAddress) ?: return
    viewModelScope.launch(ioDispatcher) { WakeOnLan.send(mac) }
}
