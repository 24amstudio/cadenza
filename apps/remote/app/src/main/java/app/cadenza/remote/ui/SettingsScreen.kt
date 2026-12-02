package app.cadenza.remote.ui

import android.content.Intent
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.cadenza.remote.BuildConfig
import app.cadenza.remote.data.LyricsTextSize
import app.cadenza.remote.data.ThemePreference
import app.cadenza.remote.model.RemoteModel
import app.cadenza.remote.model.RemoteState
import app.cadenza.remote.model.checkHostUpdate
import app.cadenza.remote.model.checkUpdates
import app.cadenza.remote.model.dismissChangelog
import app.cadenza.remote.model.hostPowerSummary
import app.cadenza.remote.model.hostUpdateMessage
import app.cadenza.remote.model.installHostUpdate
import app.cadenza.remote.model.installing
import app.cadenza.remote.model.setClipboardSyncEnabled
import app.cadenza.remote.model.showChangelog
import app.cadenza.remote.model.showError
import app.cadenza.remote.tv.TvStageActivity
import app.cadenza.remote.tv.TvStageConfig
import app.cadenza.remote.tv.TvStagePrefs
import app.cadenza.remote.ui.settings.BackgroundCard
import app.cadenza.remote.ui.settings.EnergyCard
import app.cadenza.remote.updates.Changelog

@Composable
fun SettingsScreen(
    model: RemoteModel,
    state: RemoteState,
    installUpdate: (String) -> Unit,
) {
    var name by rememberSaveable(state.clientName) { mutableStateOf(state.clientName) }
    var theme by rememberSaveable(state.theme) { mutableStateOf(state.theme) }
    var debugOpen by rememberSaveable { mutableStateOf(false) }
    val context = LocalContext.current
    val bluetoothPermissions =
        rememberLauncherForActivityResult(
            ActivityResultContracts.RequestMultiplePermissions(),
        ) { permissions ->
            val mode = state.transportMode
            if (mode == "lan" || permissions.values.all { it }) {
                model.reconnectWithTransport(mode)
            } else {
                model.showError(
                    "Bluetooth permission needed",
                    "Allow Nearby devices so Cadenza can connect to this Host over Bluetooth.",
                )
            }
        }

    fun chooseTransport(mode: String) {
        if (mode == "lan" || nearbyDevicesGranted(context)) {
            model.reconnectWithTransport(mode)
        } else {
            bluetoothPermissions.launch(nearbyDevicePermissions)
        }
    }

    if (debugOpen) {
        DebugScreen(state, onBack = { debugOpen = false }, energy = model.energyState.collectAsStateWithLifecycle().value)
        return
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 760.dp
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = if (wide) 32.dp else 20.dp, vertical = 24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(
                Modifier.widthIn(max = 1_120.dp).fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                SettingsHeader(state)
                if (wide) {
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(20.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        IdentityCard(
                            name = name,
                            theme = theme,
                            onNameChange = { name = it },
                            onThemeChange = { theme = it },
                            onSave = { model.savePreferences(name, theme) },
                            saving = state.savingPreferences,
                            modifier = Modifier.weight(1f),
                        )
                        HostCard(model, state, Modifier.weight(1f))
                    }
                } else {
                    IdentityCard(
                        name = name,
                        theme = theme,
                        onNameChange = { name = it },
                        onThemeChange = { theme = it },
                        onSave = { model.savePreferences(name, theme) },
                        saving = state.savingPreferences,
                    )
                    HostCard(model, state)
                }
                TransportCard(
                    model = model,
                    state = state,
                    chooseTransport = ::chooseTransport,
                )
                LyricsCard(model = model, state = state)
                EnergyCard(model)
                NotificationsCard(model = model, state = state)
                TasteCard(model = model, state = state)
                VolumeRockerCard(model = model, state = state)
                ClipboardCard(model = model, state = state)
                TvStageReceiverCard()
                BackgroundCard(model = model, state = state)
                SupportUpdatesCard(model, state, installUpdate, onOpenDebug = { debugOpen = true })
            }
        }
    }

    state.changelog?.let { notes ->
        AlertDialog(
            onDismissRequest = model::dismissChangelog,
            title = { Text("Changelog") },
            text = { Text(notes, Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = { TextButton(onClick = model::dismissChangelog) { Text("Close") } },
        )
    }
}

@Composable
private fun SettingsHeader(state: RemoteState) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Settings", style = MaterialTheme.typography.headlineLarge)
        Text(
            "Tune this Remote and its connection to Cadenza Host.",
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        ConnectionStatus(state)
    }
}

@Composable
private fun IdentityCard(
    name: String,
    theme: ThemePreference,
    onNameChange: (String) -> Unit,
    onThemeChange: (ThemePreference) -> Unit,
    onSave: () -> Unit,
    saving: Boolean,
    modifier: Modifier = Modifier,
) {
    SettingsCard(
        modifier = modifier,
        icon = CadenzaIcon.SETTINGS,
        title = "This Remote",
        supporting = "Set the name and appearance used on this device.",
    ) {
        OutlinedTextField(
            value = name,
            onValueChange = { onNameChange(it.take(80)) },
            modifier = Modifier.fillMaxWidth(),
            label = { Text("Remote name") },
            singleLine = true,
        )
        Text("Theme", style = MaterialTheme.typography.labelLarge)
        ChoiceRow(
            options = ThemePreference.entries.map { it.name to it.label },
            selected = theme.name,
            onSelected = { value -> onThemeChange(ThemePreference.valueOf(value)) },
        )
        ActionButton(
            "Save preferences",
            modifier = Modifier.fillMaxWidth(),
            pending = saving,
            enabled = name.isNotBlank(),
            onClick = onSave,
        )
    }
}

@Composable
private fun HostCard(
    model: RemoteModel,
    state: RemoteState,
    modifier: Modifier = Modifier,
) {
    SettingsCard(
        modifier = modifier,
        icon = CadenzaIcon.MUSIC,
        title = "Cadenza Host",
        supporting = "The host that controls Music for this Remote.",
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(state.profile?.name ?: "Not paired", style = MaterialTheme.typography.titleMedium)
            state.profile?.let { Text("${it.address}:${it.port}", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            state.hostVersion?.let { Text("Cadenza Host $it", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            ConnectionStatus(state)
        }
        TextButton(onClick = model::beginPairing, modifier = Modifier.fillMaxWidth()) { Text("Pair again") }
        if ("host.update" in state.capabilities) {
            hostUpdateMessage(state.hostUpdate)?.let { message ->
                Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ActionButton(
                    if (state.hostUpdate?.state == "ready") "Install Host update" else "Check and install Host update",
                    modifier = Modifier.fillMaxWidth(),
                    pending =
                        state.hostUpdate?.state == "checking" ||
                            state.hostUpdate?.state == "requesting" ||
                            state.hostUpdate?.state == "installing",
                    enabled = state.connected && state.hostUpdate?.state != "installing",
                ) {
                    if (state.hostUpdate?.state == "ready") model.installHostUpdate() else model.checkHostUpdate()
                }
            }
        }
        Text(
            if (state.snapshot?.allowCrossRemoteEdits == true) {
                "Remotes can change each other's requests. Host-originated playback remains controlled by Cadenza Host."
            } else {
                "Each Remote can change only its own requests. Other people's current songs are protected too."
            },
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium,
        )
        Text("Change this setting in Cadenza Host.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun LyricsCard(
    model: RemoteModel,
    state: RemoteState,
) {
    SettingsCard(
        icon = CadenzaIcon.LYRICS,
        title = "Lyrics",
        supporting = "Choose how large lyrics are drawn. The size still follows the screen width.",
    ) {
        Text("Text size", style = MaterialTheme.typography.labelLarge)
        ChoiceRow(
            options = LyricsTextSize.entries.map { it.name to it.label },
            selected = state.lyricsTextSize.name,
            onSelected = { model.setLyricsTextSize(LyricsTextSize.valueOf(it)) },
        )
    }
}

@Composable
private fun NotificationsCard(
    model: RemoteModel,
    state: RemoteState,
) {
    SettingsCard(
        icon = CadenzaIcon.MUSIC,
        title = "Notifications",
        supporting = "Choose what Cadenza Remote posts while Host plays.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Song changes", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Show a card each time Host starts another song.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Switch(
                checked = state.songChangeNotifications,
                onCheckedChange = model::setSongChangeNotifications,
                modifier = Modifier.semantics { contentDescription = "Song change notifications" },
            )
        }
    }
}

@Composable
private fun TvStageReceiverCard() {
    val context = LocalContext.current
    val prefs = remember { TvStagePrefs(context) }
    var enabled by remember {
        mutableStateOf(TvStageConfig.startsStage(isTelevision = false, manualSetting = prefs.manualSetting))
    }
    SettingsCard(
        icon = CadenzaIcon.MUSIC,
        title = "TV stage receiver",
        supporting = "Turn this device into a full-screen Cadenza stage that plays Music from your host.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("TV Stage Receiver Mode", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Shows the stage on a TV, or on a tablet connected to a display. Audio goes to the device's output.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Switch(
                checked = enabled,
                onCheckedChange = { turnedOn ->
                    prefs.manualSetting = turnedOn
                    enabled = turnedOn
                    if (turnedOn) context.startActivity(Intent(context, TvStageActivity::class.java))
                },
                modifier = Modifier.semantics { contentDescription = "TV Stage Receiver Mode" },
            )
        }
    }
}

@Composable
private fun VolumeRockerCard(
    model: RemoteModel,
    state: RemoteState,
) {
    SettingsCard(
        icon = CadenzaIcon.MUSIC,
        title = "Volume buttons",
        supporting = "Use the phone's volume buttons to change Music's volume on Host.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Volume rocker control", style = MaterialTheme.typography.titleMedium)
                Text(
                    "While Cadenza Remote is open, each press changes Music's volume on Host by 5 percent.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Switch(
                checked = state.volumeRockerControl,
                onCheckedChange = model::setVolumeRockerControl,
                modifier = Modifier.semantics { contentDescription = "Volume rocker control" },
            )
        }
    }
}

@Composable
private fun ClipboardCard(
    model: RemoteModel,
    state: RemoteState,
) {
    val hostName = state.profile?.name ?: "host"
    SettingsCard(
        icon = CadenzaIcon.BIDIRECTIONAL,
        title = "Clipboard",
        supporting = "Copy text between this phone and $hostName.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Share clipboard with $hostName", style = MaterialTheme.typography.titleMedium)
                Text(
                    "While Cadenza Remote is open on Wi-Fi, text copied here reaches $hostName, and text copied on $hostName is copied here.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Switch(
                checked = state.clipboardSyncEnabled,
                onCheckedChange = model::setClipboardSyncEnabled,
                modifier = Modifier.semantics { contentDescription = "Share clipboard with $hostName" },
            )
        }
    }
}

@Composable
private fun TasteCard(
    model: RemoteModel,
    state: RemoteState,
) {
    SettingsCard(
        icon = CadenzaIcon.MUSIC,
        title = "Taste",
        supporting = "Let Host suggest music from what this Remote plays.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Share taste on connect", style = MaterialTheme.typography.titleMedium)
                Text(
                    "Send your top artists and favorites when this Remote connects. Only names and favorite IDs are sent.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Switch(
                checked = state.tasteDigestOptIn,
                onCheckedChange = model::setTasteDigestOptIn,
                modifier = Modifier.semantics { contentDescription = "Share taste on connect" },
            )
        }
    }
}

@Composable
private fun TransportCard(
    model: RemoteModel,
    state: RemoteState,
    chooseTransport: (String) -> Unit,
) {
    SettingsCard(
        icon = CadenzaIcon.WIFI,
        title = "Connection transport",
        supporting = "Choose the path this Remote uses to reach Cadenza Host.",
    ) {
        Text(
            "Choose one connection mode. Hybrid keeps Wi-Fi and Bluetooth available and selects the healthier path automatically.",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        TransportPathIndicator(state)
        if (state.connected) {
            hostPowerSummary(state.hostBatteryPercent, state.hostCharging, state.hostThermal)?.let { line ->
                Text(line, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
        Text("Connection mode", style = MaterialTheme.typography.labelLarge)
        ChoiceRow(
            options = listOf("lan" to "Wi-Fi / LAN", "ble" to "Bluetooth", "hybrid" to "Hybrid"),
            selected = state.transportMode,
            onSelected = chooseTransport,
        )
        HorizontalDivider()
        Text("Transport preference", style = MaterialTheme.typography.labelLarge)
        Text(
            "The Host blends this preference with its own limits and priorities.",
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium,
        )
        ChoiceRow(
            options =
                listOf(
                    "latency" to "Latency",
                    "balanced" to "Balanced",
                    "remote_efficiency" to "Battery",
                    "reliability" to "Reliability",
                ),
            selected = state.transportPreference,
            onSelected = model::setTransportPreference,
        )
        state.effectiveTransport?.let { decision ->
            Text(
                "Negotiated primary path: " +
                    when (decision.selected) {
                        "ble" -> "Bluetooth"
                        "lan", "wifi", "ethernet" -> "Wi-Fi / LAN"
                        else -> "Unavailable"
                    },
                style = MaterialTheme.typography.bodyMedium,
            )
            Text(
                "Host ${decision.hostPreference} · Remote ${decision.remotePreference ?: state.transportPreference} · " +
                    "${decision.confidence} confidence",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

@Composable
private fun SupportUpdatesCard(
    model: RemoteModel,
    state: RemoteState,
    installUpdate: (String) -> Unit,
    onOpenDebug: () -> Unit,
) {
    var installAfterCheck by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(state.updateBusy, state.stagedUpdate) {
        if (installAfterCheck && !state.updateBusy) {
            installAfterCheck = false
            state.stagedUpdate?.let(installUpdate)
        }
    }
    SettingsCard(
        icon = CadenzaIcon.ANALYTICS,
        title = "Support and updates",
        supporting = "Diagnostics and release tools stay on this device.",
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text("Diagnostics", style = MaterialTheme.typography.titleMedium)
                Text("Inspect device usage and recent errors.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            TextButton(onClick = onOpenDebug) { Text("Open Debug") }
        }
        HorizontalDivider()
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("Cadenza Remote ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.titleMedium)
            Text(
                "${BuildConfig.BUILD_PROFILE} · ${BuildConfig.BUILD_ID}",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                TextButton(onClick = { model.showChangelog() }, modifier = Modifier.weight(1f)) {
                    Text("Changes in this build")
                }
                TextButton(
                    onClick = { model.showChangelog(compare = true) },
                    modifier = Modifier.weight(1f),
                    enabled = !state.comparingChanges,
                ) { Text("Compare published changes") }
            }
            ActionButton(
                if (state.stagedUpdate == null) "Check and install updates" else "Install update",
                modifier = Modifier.fillMaxWidth(),
                pending = state.updateBusy || state.installationBusy,
                enabled = BuildConfig.AUTOMATIC_UPDATES,
                onClick = {
                    state.stagedUpdate?.let(installUpdate)
                        ?: run {
                            installAfterCheck = true
                            model.checkUpdates()
                        }
                },
            )
            if (!BuildConfig.AUTOMATIC_UPDATES) {
                Text("Automatic updates are disabled in this build.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            val context = LocalContext.current
            // Read on each composition, so the prompt disappears as soon as the user grants the permission and comes back.
            if (BuildConfig.AUTOMATIC_UPDATES && !context.packageManager.canRequestPackageInstalls()) {
                Text(
                    "Allow Cadenza to install updates, so an update from Cadenza Host can be installed.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                TextButton(
                    onClick = {
                        context.startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, "package:${context.packageName}".toUri())
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                    },
                ) { Text("Allow installs from Cadenza") }
            }
        }
    }
}

@Composable
internal fun SettingsCard(
    icon: CadenzaIcon,
    title: String,
    supporting: String,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    Surface(
        modifier = modifier,
        shape = MaterialTheme.shapes.extraLarge,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        tonalElevation = 1.dp,
    ) {
        Column(
            Modifier.padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
            content = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Surface(
                        Modifier.size(44.dp),
                        shape = MaterialTheme.shapes.large,
                        color = MaterialTheme.colorScheme.primaryContainer,
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                cadenzaVector(icon),
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.onPrimaryContainer,
                                modifier = Modifier.size(22.dp),
                            )
                        }
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(title, style = MaterialTheme.typography.titleLarge)
                        Text(supporting, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                content()
            },
        )
    }
}

@Composable
internal fun ChoiceRow(
    options: List<Pair<String, String>>,
    selected: String,
    onSelected: (String) -> Unit,
) {
    Row(
        Modifier.horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        options.forEach { (value, label) ->
            FilterChip(
                selected = selected == value,
                onClick = { onSelected(value) },
                label = { Text(label) },
            )
        }
    }
}
