package app.cadenza.remote.model

import android.app.Application
import android.os.SystemClock
import androidx.lifecycle.viewModelScope
import app.cadenza.remote.data.ClockSync
import app.cadenza.remote.data.HostProfile
import app.cadenza.remote.data.PairingInvitation
import app.cadenza.remote.data.Wire
import app.cadenza.remote.network.BleConnection
import app.cadenza.remote.network.BleLinkPolicy
import app.cadenza.remote.network.HostConnection
import app.cadenza.remote.network.HybridConnection
import app.cadenza.remote.network.PrioritizedFrameQueue
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONObject

internal fun RemoteModel.openConnection() {
    disconnect()
    val invite = invitation
    val profile = mutable.value.profile
    val fallback = connectionFallback(invite, profile)
    val endpoint = fallback?.let { if (invite != null) it else endpoints.next(it, SystemClock.elapsedRealtime()) }
    activeEndpoint = endpoint
    val host = endpoint?.address.orEmpty()
    val port = endpoint?.port ?: 0
    val version = ++generation
    clock.reset()
    clock.readyUncertaintyMs = if (transportMode == "lan") ClockSync.LAN_READY_UNCERTAINTY_MS else ClockSync.BLUETOOTH_READY_UNCERTAINTY_MS
    lastHeartbeatAt = 0
    // A new session starts its liveness clock now, not at the previous session's last frame.
    lastReceivedAt = SystemClock.elapsedRealtime()
    mutable.update { it.copy(connecting = true, connectionIssue = null, clockUncertaintyMs = null, linkRoundTripMs = null) }
    connection =
        if (transportMode == "ble") {
            BleConnection(
                getApplication(),
                opened = {
                    viewModelScope.launch {
                        if (version != generation) return@launch
                        sendHandshakeChecked(invite, profile, version)
                    }
                },
                received = { frame ->
                    val accepted = frameQueue.offer(PrioritizedFrameQueue.Item(version, frame))
                    if (!accepted) {
                        viewModelScope.launch { connectionClosed(version, "Host messages arrived faster than they could be applied.") }
                    } else {
                        frameSignal.trySend(Unit)
                    }
                },
                closed = { message -> viewModelScope.launch { connectionClosed(version, message) } },
            )
        } else if (transportMode == "hybrid") {
            HybridConnection(
                getApplication(),
                host,
                port,
                opened = {
                    viewModelScope.launch {
                        if (version != generation) return@launch
                        sendHandshakeChecked(invite, profile, version)
                    }
                },
                received = { frame ->
                    val accepted = frameQueue.offer(PrioritizedFrameQueue.Item(version, frame))
                    if (!accepted) {
                        viewModelScope.launch { connectionClosed(version, "Host messages arrived faster than they could be applied.") }
                    } else {
                        frameSignal.trySend(Unit)
                    }
                },
                closed = { message -> viewModelScope.launch { connectionClosed(version, message) } },
                wakeMac = profile?.let { preferences.getString("host_mac." + it.hostId) },
            )
        } else {
            HostConnection(
                host,
                port,
                opened = {
                    viewModelScope.launch {
                        if (version != generation) return@launch
                        sendHandshakeChecked(invite, profile, version)
                    }
                },
                received = { frame ->
                    val accepted = frameQueue.offer(PrioritizedFrameQueue.Item(version, frame))
                    if (!accepted) {
                        viewModelScope.launch { connectionClosed(version, "Host messages arrived faster than they could be applied.") }
                    } else {
                        frameSignal.trySend(Unit)
                    }
                },
                closed = { message -> viewModelScope.launch { connectionClosed(version, message) } },
            )
        }
    connection = connection?.let { MeteredConnection(it, traffic) }
    connection?.connect()
    clockJob =
        viewModelScope.launch {
            delay(
                when (transportMode) {
                    "lan" -> 6_000L
                    "ble" -> 12_000L
                    else -> 20_000L
                },
            )
            if (version == generation &&
                !mutable.value.connected
            ) {
                connectionClosed(
                    version,
                    if (transportMode == "ble") {
                        "Cadenza Host did not answer over Bluetooth. Keep Bluetooth on near the Host, then try again."
                    } else {
                        "Host did not finish the connection handshake."
                    },
                )
            }
        }
}

internal suspend fun RemoteModel.sendHandshake(
    invite: PairingInvitation?,
    profile: HostProfile?,
    version: Int,
) {
    val exchange = if (invite != null || pairingPin != null) startKeyExchange() else null
    val frame = handshake.frame(invite, profile, pairingPin, exchange, transportMode != "lan")
    if (version != generation) return
    frame.put("request_id", id())
    connection?.send(frame)
}

internal suspend fun RemoteModel.sendHandshakeChecked(
    invite: PairingInvitation?,
    profile: HostProfile?,
    version: Int,
) {
    try {
        sendHandshake(invite, profile, version)
    } catch (error: Exception) {
        if (version != generation) return
        showError("Pair this Remote again", error.message ?: "The saved credential could not be read.")
        disconnect()
    }
}

internal fun RemoteModel.connectionClosed(
    version: Int,
    message: String,
) {
    if (version != generation) return
    reportLog("warning", "connection.closed", message)
    activeEndpoint?.let { endpoints.failed(it, SystemClock.elapsedRealtime()) }
    val wasConnected = mutable.value.connected
    disconnect()
    mutable.update {
        it.copy(
            connected = false,
            connecting = false,
            connectionIssue = message,
            searching = false,
            preparing = false,
            lyricsLoading = false,
        )
    }
    clockJob?.cancel()
    if (invitation != null || pairingPin != null) {
        showError("Could not pair", message)
        return
    }
    // A Bluetooth drop or a failed attempt is routine, so the watchdog retries it quietly. The user is asked only
    // when a permission or the adapter blocks it, or when the retries keep failing.
    if (transportMode == "ble" && BleLinkPolicy.needsPrompt(message, ++bleFailures)) {
        bleFailures = 0
        showError("Could not connect over Bluetooth", message)
        return
    }
    watchdogHostUnavailable(message, wasConnected)
}

internal fun RemoteModel.pingClock() {
    lastClockSentAt = SystemClock.elapsedRealtime()
    connection?.send(
        Wire
            .frame("clock")
            .put("request_id", id())
            .put("clock", JSONObject().put("sent_at_remote_ms", SystemClock.elapsedRealtime())),
    )
}
