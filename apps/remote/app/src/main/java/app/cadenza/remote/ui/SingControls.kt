package app.cadenza.remote.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.VerticalSlider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import app.cadenza.remote.data.CurrentPlayback
import app.cadenza.remote.model.RemoteModel
import app.cadenza.remote.model.RemoteState
import org.json.JSONObject

@Composable
internal fun SingControls(
    model: RemoteModel,
    state: RemoteState,
    current: CurrentPlayback,
    modifier: Modifier = Modifier,
) {
    if ("sing.mode" !in state.capabilities) return
    val sing = state.snapshot?.sing ?: return
    val pendingKeys = model.pending.values.map { it.key }
    val pendingEnable = "sing.enable" in pendingKeys
    val pendingDisable = "sing.disable" in pendingKeys
    val pendingMix = "sing.mix" in pendingKeys
    val isActive = sing.status == "active"
    val canStart = sing.status == "ready" || sing.status == "unavailable" || sing.status == "failed"
    var startRequested by remember(current.occurrenceId) { mutableStateOf(false) }
    var stopRequested by remember(current.occurrenceId) { mutableStateOf(false) }
    var editingLevel by remember(current.occurrenceId) { mutableStateOf(false) }
    var failureDialogDismissed by rememberSaveable(current.occurrenceId) { mutableStateOf(false) }
    val slider = remember(current.occurrenceId) { SliderState(trackRange = 0f..100f) }
    val starting = startRequested || pendingEnable || sing.status == "preparing"
    val stopping = sing.status != "ready" && (stopRequested || pendingDisable)
    val busy = starting || stopping || pendingMix
    val showSlider = isActive || (stopping && sing.status != "failed")
    val canAdjust = state.connected && isActive && !busy

    fun requestStart() {
        if (!state.connected || !canStart || busy) return
        startRequested = true
        model.command(
            JSONObject().put("kind", "sing.enable").put("occurrence_id", current.occurrenceId),
            "sing.enable",
        )
    }

    fun submitVocalTarget(target: Int) {
        if (!canAdjust) return
        if (target == 100) {
            stopRequested = true
            model.command(
                JSONObject().put("kind", "sing.disable").put("occurrence_id", current.occurrenceId),
                "sing.disable",
            )
        } else if (target != sing.vocalPercent) {
            model.command(
                JSONObject()
                    .put("kind", "sing.mix")
                    .put("occurrence_id", current.occurrenceId)
                    .put("vocal_percent", target),
                "sing.mix",
            )
        }
    }

    LaunchedEffect(sing.status, state.connected, state.notice?.id, state.prompt?.id) {
        if (!state.connected || state.notice != null || state.prompt != null || sing.status == "failed") {
            startRequested = false
            stopRequested = false
        } else {
            if (sing.status == "active") startRequested = false
            if (sing.status == "ready") stopRequested = false
        }
    }

    LaunchedEffect(sing.status) {
        if (sing.status == "failed") failureDialogDismissed = false
    }

    LaunchedEffect(sing.status, sing.vocalPercent, pendingMix, pendingDisable, stopRequested, editingLevel) {
        if (!editingLevel && !pendingMix && !pendingDisable && !stopRequested) {
            slider.value = sing.vocalPercent.toFloat()
        }
    }

    if (showSlider) {
        val sliderStateDescription =
            when {
                stopping -> "Stopping Sing, ${slider.value.toInt()}%"
                pendingMix -> "Updating Sing, ${slider.value.toInt()}%"
                else -> "${slider.value.toInt()}% vocal level"
            }
        VocalLevelControl(
            slider = slider,
            stateDescription = sliderStateDescription,
            enabled = canAdjust,
            busy = busy,
            onValueChange = {
                editingLevel = true
                slider.value = it
            },
            onValueChangeFinished = {
                editingLevel = false
                submitVocalTarget(slider.value.toInt().coerceIn(0, 100))
            },
            modifier = modifier,
        )
    } else {
        val buttonDescription =
            when {
                starting -> "Starting Sing, 50%"
                sing.status == "failed" -> "Retry Sing at 50%"
                else -> "Start Sing at 50%"
            }
        FilledIconButton(
            onClick = ::requestStart,
            enabled = state.connected && canStart && !busy,
            modifier = modifier.size(SING_BUTTON_SIZE),
        ) {
            if (starting) {
                CircularProgressIndicator(
                    Modifier
                        .size(22.dp)
                        .semantics { contentDescription = buttonDescription },
                    strokeWidth = 2.dp,
                )
            } else {
                Icon(cadenzaVector(CadenzaIcon.MIC), contentDescription = buttonDescription)
            }
        }
    }

    if (sing.status == "failed" && !failureDialogDismissed) {
        AlertDialog(
            onDismissRequest = { failureDialogDismissed = true },
            title = { Text("Sing couldn't start") },
            text = { Text(sing.issue ?: "Local audio processing is unavailable.") },
            confirmButton = {
                TextButton(
                    onClick = {
                        failureDialogDismissed = true
                        requestStart()
                    },
                    enabled = state.connected && !pendingEnable,
                ) { Text("Retry") }
            },
            dismissButton = {
                TextButton(onClick = { failureDialogDismissed = true }) { Text("Close") }
            },
        )
    }
}

@Composable
private fun VocalLevelControl(
    slider: SliderState,
    stateDescription: String,
    enabled: Boolean,
    busy: Boolean,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = MaterialTheme.shapes.extraLarge,
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        tonalElevation = 1.dp,
        modifier = modifier,
    ) {
        Column(
            Modifier.padding(horizontal = 4.dp, vertical = 6.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text("${slider.value.toInt()}%", style = MaterialTheme.typography.labelLarge)
            VerticalSlider(
                state = slider,
                onValueChange = onValueChange,
                onValueChangeFinished = onValueChangeFinished,
                modifier =
                    Modifier
                        .height(SING_SLIDER_HEIGHT)
                        .width(48.dp)
                        .semantics {
                            contentDescription = SLIDER_DESCRIPTION
                            this.stateDescription = stateDescription
                        },
                enabled = enabled,
                topToBottom = false,
            )
            if (busy) {
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
            } else {
                Text("Vocal", style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

private const val SLIDER_DESCRIPTION = "Sing vocal level. 100% turns Sing off"
private val SING_BUTTON_SIZE = 56.dp
private val SING_SLIDER_HEIGHT = 128.dp
