package app.cadenza.remote.ui.hub

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.cadenza.remote.model.RemoteModel
import app.cadenza.remote.model.RemoteState
import app.cadenza.remote.model.hostPowerSummary
import app.cadenza.remote.model.offerWifiShare
import app.cadenza.remote.model.wakeHost
import app.cadenza.remote.ui.TransportPathIndicator

@Composable
fun HubScreen(
    model: RemoteModel,
    state: RemoteState,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        HostStatusCard(state)
        ClipboardCard(model, state)
        QuickControlsCard(model, state)
    }
}

@Composable
private fun HostStatusCard(state: RemoteState) {
    Card(Modifier.fillMaxWidth()) {
        Column(
            Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(state.profile?.name ?: "Cadenza Host", style = MaterialTheme.typography.titleLarge)
            Text(linkLabel(state), style = MaterialTheme.typography.bodyMedium)
            TransportPathIndicator(state)
            hostPowerSummary(state.hostBatteryPercent, state.hostCharging, state.hostThermal)?.let {
                Text(it, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
private fun ClipboardCard(
    model: RemoteModel,
    state: RemoteState,
) {
    Card(Modifier.fillMaxWidth()) {
        Column(
            Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Clipboard", style = MaterialTheme.typography.titleMedium)
            Text(
                state.latestClipboardPreview ?: "Copies on this phone and on the Host appear here.",
                style = MaterialTheme.typography.bodyMedium,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = { model.clipboardSync.sendPrimaryClip() },
                    enabled = state.connected && state.clipboardSyncEnabled,
                ) { Text("Push") }
                OutlinedButton(
                    onClick = { model.clipboardSync.copyLatest() },
                    enabled = state.latestClipboardPreview != null,
                ) { Text("Copy") }
            }
        }
    }
}

@Composable
private fun QuickControlsCard(
    model: RemoteModel,
    state: RemoteState,
) {
    Card(Modifier.fillMaxWidth()) {
        Column(
            Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Quick controls", style = MaterialTheme.typography.titleMedium)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(
                    onClick = { model.offerWifiShare() },
                    enabled = state.connected,
                ) { Text("Share Wi-Fi") }
                OutlinedButton(
                    onClick = { model.wakeHost() },
                    enabled = !state.connected,
                ) { Text("Wake Host") }
            }
        }
    }
}

private fun linkLabel(state: RemoteState): String =
    when {
        state.connected -> "Connected"
        state.connecting -> "Nearby"
        else -> "Offline"
    }
