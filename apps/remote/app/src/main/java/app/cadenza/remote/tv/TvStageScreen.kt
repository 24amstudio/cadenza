package app.cadenza.remote.tv

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.net.toUri
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import app.cadenza.remote.data.LyricLine
import app.cadenza.remote.ui.lyrics.activeLineIndices
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/** The 10-foot stage. It is driven by a TV remote, so every control has a key, and the picture stays on OLED-safe colors. */
@Composable
internal fun TvStageScreen(
    model: TvStageModel,
    onExit: () -> Unit,
) {
    val state by model.state.collectAsState()
    var address by remember { mutableStateOf(model.savedAddress.orEmpty()) }
    var addressError by remember { mutableStateOf(false) }
    var lipSync by remember { mutableStateOf(model.lipSyncOffsetMs) }
    var lyricsVisible by remember { mutableStateOf(false) }
    LaunchedEffect(state.suite?.trackId) { lyricsVisible = false }
    BackHandler {
        if (lyricsVisible) lyricsVisible = false else onExit()
    }
    Box(
        modifier =
            Modifier
                .fillMaxSize()
                .background(Color.Black)
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                    when (event.key) {
                        Key.MediaPlayPause -> model.sendCommand(togglePlayback(state.playing))
                        Key.MediaPlay -> model.sendCommand("playback.resume")
                        Key.MediaPause -> model.sendCommand("playback.pause")
                        Key.MediaNext -> model.sendCommand("playback.skip")
                        Key.MediaPrevious -> model.sendCommand("playback.previous")
                        Key.MediaFastForward -> lipSync = nudge(model, lipSync, 10)
                        Key.MediaRewind -> lipSync = nudge(model, lipSync, -10)
                        else -> return@onPreviewKeyEvent false
                    }
                    true
                },
        contentAlignment = Alignment.Center,
    ) {
        when {
            state.phase == TvStageState.Phase.PAIRING -> PairingPanel(model.savedAddress, state.pin)
            state.suite == null && state.phase == TvStageState.Phase.OFFLINE ->
                StatusPanel(
                    "Reconnecting to Cadenza",
                    "This TV reconnects when the host is back on the network.",
                )
            state.suite == null && model.savedAddress == null ->
                AddressPanel(
                    address = address,
                    error = addressError,
                    onAddress = { address = it },
                    onConnect = {
                        addressError = !model.connect(address)
                    },
                )
            state.suite == null -> StatusPanel("Waiting for music", "Play something on your host to start.")
            else ->
                NowPlaying(
                    state = state,
                    lipSync = lipSync,
                    lyricsVisible = lyricsVisible,
                    onLyricsVisible = { lyricsVisible = it },
                    onCommand = model::sendCommand,
                )
        }
    }
}

private fun togglePlayback(playing: Boolean): String = if (playing) "playback.pause" else "playback.resume"

private fun nudge(
    model: TvStageModel,
    current: Int,
    step: Int,
): Int {
    val next = (current + step).coerceIn(0, TvStagePrefs.MAX_LIP_SYNC_MS)
    model.setLipSyncOffsetMs(next)
    return next
}

@Composable
private fun PairingPanel(
    address: String?,
    pin: String?,
) {
    val approvalUrl = if (address != null && pin != null) TvStageConfig.approvalUrl(address, pin) else null
    val qr = remember(approvalUrl) { approvalUrl?.let { pairingQrBitmap(it, QR_PIXELS) } }
    Row(horizontalArrangement = Arrangement.spacedBy(72.dp), verticalAlignment = Alignment.CenterVertically) {
        qr?.let {
            Image(
                bitmap = it.asImageBitmap(),
                contentDescription = "QR code that opens Cadenza to approve this TV",
                modifier = Modifier.size(360.dp),
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Text("Approve this TV", color = Color.White, fontSize = 40.sp, fontWeight = FontWeight.SemiBold)
            Text(pin.orEmpty(), color = Color.White, fontSize = 128.sp, fontWeight = FontWeight.Bold)
            Text(
                "Scan the code with a phone, or enter this PIN in Cadenza on your host.",
                color = Color.White.copy(alpha = 0.7f),
                fontSize = 22.sp,
                modifier = Modifier.widthIn(max = 520.dp),
            )
        }
    }
}

private const val QR_PIXELS = 512

@Composable
private fun StatusPanel(
    title: String,
    detail: String,
) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, color = Color.White, fontSize = 40.sp, fontWeight = FontWeight.SemiBold)
        Text(detail, color = Color.White.copy(alpha = 0.7f), fontSize = 22.sp)
    }
}

@Composable
private fun AddressPanel(
    address: String,
    error: Boolean,
    onAddress: (String) -> Unit,
    onConnect: () -> Unit,
) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp),
        modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(24.dp),
    ) {
        Text("Connect to Cadenza", color = Color.White, fontSize = 36.sp, fontWeight = FontWeight.SemiBold)
        Text(
            "Type the TV address shown in Cadenza Host settings, such as 192.168.1.10:8765.",
            color = Color.White.copy(alpha = 0.7f),
            fontSize = 20.sp,
        )
        OutlinedTextField(
            value = address,
            onValueChange = onAddress,
            singleLine = true,
            isError = error,
            label = { Text("Host address") },
            modifier = Modifier.fillMaxWidth(),
        )
        if (error) Text("Use a local address that starts with the Host's IP address.", color = Color(0xFFFF8A8A))
        Button(onClick = onConnect) { Text("Connect") }
    }
}

@Composable
private fun NowPlaying(
    state: TvStageState,
    lipSync: Int,
    lyricsVisible: Boolean,
    onLyricsVisible: (Boolean) -> Unit,
    onCommand: (String) -> Unit,
) {
    val suite = state.suite ?: return
    val artwork = rememberRemoteBitmap(suite.artworkUrl)
    var active by remember { mutableStateOf(emptyList<Int>()) }
    var positionMs by remember(suite.trackId) { mutableLongStateOf(0L) }
    LaunchedEffect(state.playing, state.clockPositionMs, state.clockSinceMs, state.clockRate, state.video?.userOffsetMs, lipSync) {
        var lastProgressUpdate = 0L
        while (isActive) {
            val now = SystemClock.elapsedRealtime()
            val position = state.positionAt(now)
            val lyricPosition = position - lipSync - (state.video?.userOffsetMs ?: 0L)
            val indices = activeLineIndices(suite.lines, lyricPosition)
            if (indices != active) active = indices
            if (now - lastProgressUpdate >= PROGRESS_INTERVAL_MS) {
                positionMs = position
                lastProgressUpdate = now
            }
            delay(FRAME_MS)
        }
    }
    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val coverSize = minOf(maxWidth * 0.39f, maxHeight * 0.37f)
        artwork?.let { bitmap ->
            Image(
                bitmap = bitmap.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().blur(48.dp),
            )
        }
        Box(
            modifier =
                Modifier
                    .fillMaxSize()
                    .background(
                        Brush.horizontalGradient(
                            listOf(
                                Color.Black.copy(alpha = 0.74f),
                                Color.Black.copy(alpha = 0.5f),
                                Color.Black.copy(alpha = 0.76f),
                            ),
                        ),
                    ),
        )
        state.video?.let { video -> KaraokeVideo(video.mediaUrl, video.subtitleUrl) }
        Column(
            modifier = Modifier.fillMaxSize().padding(horizontal = 64.dp, vertical = 44.dp),
            verticalArrangement = Arrangement.spacedBy(28.dp),
        ) {
            Row(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(64.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(
                    modifier = Modifier.width(coverSize),
                    verticalArrangement = Arrangement.spacedBy(20.dp),
                ) {
                    if (artwork != null) {
                        Image(
                            bitmap = artwork.asImageBitmap(),
                            contentDescription = "${suite.title} album artwork",
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.size(coverSize).clip(RoundedCornerShape(24.dp)),
                        )
                    } else {
                        Box(
                            modifier =
                                Modifier
                                    .size(coverSize)
                                    .clip(RoundedCornerShape(24.dp))
                                    .background(Color.White.copy(alpha = 0.12f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text("♫", color = Color.White, fontSize = 96.sp)
                        }
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(suite.title, color = Color.White, fontSize = 34.sp, fontWeight = FontWeight.SemiBold)
                        Text(suite.artist, color = Color.White.copy(alpha = 0.88f), fontSize = 24.sp)
                        suite.quality?.let { Text(it, color = Color.White.copy(alpha = 0.82f), fontSize = 18.sp) }
                    }
                }
                TvStageLyrics(
                    lines = suite.lines,
                    activeIndices = active,
                    lyricsVisible = lyricsVisible,
                    modifier = Modifier.weight(1f).fillMaxSize(),
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(32.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    val progress =
                        if (suite.durationMs > 0L) {
                            (positionMs.toFloat() / suite.durationMs.toFloat()).coerceIn(0f, 1f)
                        } else {
                            0f
                        }
                    Box(
                        modifier =
                            Modifier
                                .fillMaxWidth()
                                .height(6.dp)
                                .clip(RoundedCornerShape(999.dp))
                                .background(Color.White.copy(alpha = 0.4f))
                                .semantics {
                                    contentDescription = "Playback position"
                                    progressBarRangeInfo = ProgressBarRangeInfo(progress, 0f..1f)
                                    stateDescription =
                                        "${formatTime(positionMs)} elapsed, " +
                                        "${formatTime((suite.durationMs - positionMs).coerceAtLeast(0L))} remaining"
                                },
                    ) {
                        Box(
                            modifier =
                                Modifier
                                    .fillMaxWidth(progress)
                                    .fillMaxSize()
                                    .background(Color.White),
                        )
                    }
                    Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                        Text(formatTime(positionMs), color = Color.White.copy(alpha = 0.86f), fontSize = 18.sp)
                        Text(
                            "-${formatTime((suite.durationMs - positionMs).coerceAtLeast(0L))}",
                            color = Color.White.copy(alpha = 0.86f),
                            fontSize = 18.sp,
                        )
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    StageControl("Previous", "Previous track") { onCommand("playback.previous") }
                    StageControl(if (state.playing) "Pause" else "Play", if (state.playing) "Pause playback" else "Play playback") {
                        onCommand(togglePlayback(state.playing))
                    }
                    StageControl("Next", "Next track") { onCommand("playback.skip") }
                    if (suite.lines.isNotEmpty()) {
                        Button(
                            onClick = { onLyricsVisible(!lyricsVisible) },
                            modifier =
                                Modifier
                                    .heightIn(min = 64.dp)
                                    .semantics {
                                        stateDescription = if (lyricsVisible) "Lyrics shown" else "Lyrics hidden"
                                    },
                        ) {
                            Text("Lyrics", fontSize = 20.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun StageControl(
    label: String,
    description: String,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        modifier = Modifier.heightIn(min = 64.dp).semantics { contentDescription = description },
    ) {
        Text(label, fontSize = 20.sp)
    }
}

@Composable
private fun TvStageLyrics(
    lines: List<LyricLine>,
    activeIndices: List<Int>,
    lyricsVisible: Boolean,
    modifier: Modifier = Modifier,
) {
    val timed = lines.any { it.endMs > it.startMs }
    val firstActive = activeIndices.firstOrNull()
    val lastActive = activeIndices.lastOrNull()
    Column(
        modifier =
            modifier
                .clip(RoundedCornerShape(28.dp))
                .background(Color.Black.copy(alpha = 0.2f))
                .padding(32.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Text("Lyrics", color = Color.White.copy(alpha = 0.86f), fontSize = 22.sp, fontWeight = FontWeight.Medium)
        if (lines.isEmpty()) {
            Text(
                "Lyrics aren’t available for this song.",
                color = Color.White,
                fontSize = 32.sp,
                modifier = Modifier.padding(top = 20.dp),
            )
        } else if (!timed && lyricsVisible) {
            LazyColumn(
                modifier =
                    Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .focusable()
                        .padding(top = 20.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                items(lines, key = { it.id }) { line ->
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(line.text, color = Color.White, fontSize = 32.sp, lineHeight = 40.sp)
                        line.translation?.let { Text(it, color = Color.White.copy(alpha = 0.84f), fontSize = 22.sp) }
                    }
                }
            }
        } else if (!timed) {
            Column(modifier = Modifier.padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                lines.take(2).forEach { line ->
                    Text(line.text, color = Color.White, fontSize = 38.sp, lineHeight = 46.sp)
                    line.translation?.let { Text(it, color = Color.White.copy(alpha = 0.84f), fontSize = 24.sp) }
                }
            }
        } else {
            Column(
                modifier = Modifier.fillMaxWidth().padding(top = 24.dp),
                verticalArrangement = Arrangement.spacedBy(22.dp),
            ) {
                if (lyricsVisible && firstActive != null && firstActive > 0) {
                    Text(
                        lines[firstActive - 1].text,
                        color = Color.White.copy(alpha = 0.56f),
                        fontSize = 30.sp,
                        lineHeight = 38.sp,
                    )
                }
                if (activeIndices.isEmpty()) {
                    Text("Lyrics follow the song.", color = Color.White, fontSize = 44.sp, lineHeight = 54.sp)
                } else {
                    Column(
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        activeIndices.forEach { index ->
                            val line = lines.getOrNull(index) ?: return@forEach
                            Text(
                                text = line.text,
                                color = Color.White,
                                fontSize = if (lyricsVisible) 48.sp else 42.sp,
                                lineHeight = if (lyricsVisible) 58.sp else 50.sp,
                                fontWeight = FontWeight.Bold,
                                textAlign = lyricAlignment(line.align),
                            )
                            line.translation?.let {
                                Text(it, color = Color.White.copy(alpha = 0.9f), fontSize = 28.sp, lineHeight = 36.sp)
                            }
                        }
                    }
                }
                if (lyricsVisible && lastActive != null && lastActive < lines.lastIndex) {
                    Text(
                        lines[lastActive + 1].text,
                        color = Color.White.copy(alpha = 0.56f),
                        fontSize = 30.sp,
                        lineHeight = 38.sp,
                    )
                }
            }
        }
    }
}

private fun lyricAlignment(align: String): TextAlign =
    when (align) {
        "center" -> TextAlign.Center
        "end" -> TextAlign.End
        else -> TextAlign.Start
    }

private fun formatTime(milliseconds: Long): String {
    val totalSeconds = (milliseconds / 1_000L).coerceAtLeast(0L)
    return "${totalSeconds / 60}:${(totalSeconds % 60).toString().padStart(2, '0')}"
}

@Composable
private fun KaraokeVideo(
    mediaUrl: String,
    subtitleUrl: String,
) {
    val context = LocalContext.current
    val player =
        remember(mediaUrl) {
            ExoPlayer.Builder(context).build().apply {
                val subtitle =
                    MediaItem.SubtitleConfiguration
                        .Builder(subtitleUrl.toUri())
                        .setMimeType(MimeTypes.TEXT_VTT)
                        .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                        .build()
                setMediaItem(
                    MediaItem
                        .Builder()
                        .setUri(mediaUrl)
                        .setSubtitleConfigurations(listOf(subtitle))
                        .build(),
                )
                prepare()
                playWhenReady = true
            }
        }
    DisposableEffect(player) { onDispose { player.release() } }
    AndroidView(factory = {
        PlayerView(it).apply {
            this.player = player
            useController = false
        }
    }, modifier = Modifier.fillMaxSize())
}

/** Downloads one LAN artwork image. A failure leaves the stage on its black background. */
@Composable
private fun rememberRemoteBitmap(url: String?): Bitmap? {
    var bitmap by remember(url) { mutableStateOf<Bitmap?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(url) {
        if (url == null) return@LaunchedEffect
        scope.launch {
            bitmap = withContext(Dispatchers.IO) { fetchBitmap(url) }
        }
    }
    return bitmap
}

private val artworkClient = OkHttpClient()

private fun fetchBitmap(url: String): Bitmap? =
    runCatching {
        artworkClient.newCall(Request.Builder().url(url).build()).execute().use { response ->
            if (!response.isSuccessful) return null
            BitmapFactory.decodeStream(response.body.byteStream())
        }
    }.getOrNull()

private const val PROGRESS_INTERVAL_MS = 500L
private const val FRAME_MS = 16L
