package app.cadenza.remote.model

import android.app.Application
import android.os.Build
import android.os.SystemClock
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.cadenza.remote.BuildConfig
import app.cadenza.remote.CadenzaApplication
import app.cadenza.remote.background.BackgroundSettings
import app.cadenza.remote.background.BackgroundSettingsStore
import app.cadenza.remote.clipboard.AndroidClipboardPort
import app.cadenza.remote.clipboard.ClipboardSync
import app.cadenza.remote.data.ARTWORK_DISK_BYTES
import app.cadenza.remote.data.ArtworkDiskCache
import app.cadenza.remote.data.ClockSync
import app.cadenza.remote.data.EffectiveTransportDecision
import app.cadenza.remote.data.HostProfile
import app.cadenza.remote.data.HostSnapshot
import app.cadenza.remote.data.LyricDocument
import app.cadenza.remote.data.LyricsTextSize
import app.cadenza.remote.data.PairingInvitation
import app.cadenza.remote.data.Song
import app.cadenza.remote.data.SongStatistic
import app.cadenza.remote.data.ThemePreference
import app.cadenza.remote.data.TransportPathStatus
import app.cadenza.remote.data.UpdateConfiguration
import app.cadenza.remote.data.Wire
import app.cadenza.remote.data.counter
import app.cadenza.remote.data.deviceName
import app.cadenza.remote.data.nullableString
import app.cadenza.remote.data.objects
import app.cadenza.remote.energy.EnergyAssessor
import app.cadenza.remote.energy.EnergyMonitor
import app.cadenza.remote.energy.EnergySettingsStore
import app.cadenza.remote.media.LyricBoundaryTicker
import app.cadenza.remote.media.PlaybackKeepAlive
import app.cadenza.remote.media.RemoteMediaActions
import app.cadenza.remote.media.RemoteMediaSession
import app.cadenza.remote.media.SessionNotification
import app.cadenza.remote.media.SessionStatus
import app.cadenza.remote.media.SilentPlaybackKeepAlive
import app.cadenza.remote.media.SongChangeNotifier
import app.cadenza.remote.media.isSongChange
import app.cadenza.remote.motion.MotionAssembly
import app.cadenza.remote.motion.MotionStore
import app.cadenza.remote.network.BleConnection
import app.cadenza.remote.network.BluetoothAdapterMonitor
import app.cadenza.remote.network.EndpointPool
import app.cadenza.remote.network.HostConnection
import app.cadenza.remote.network.HostDiscovery
import app.cadenza.remote.network.HostLivenessPolicy
import app.cadenza.remote.network.HybridConnection
import app.cadenza.remote.network.LocalEndpoint
import app.cadenza.remote.network.NetworkMonitor
import app.cadenza.remote.network.PathMeasurement
import app.cadenza.remote.network.PathMeasurementService
import app.cadenza.remote.network.PrioritizedFrameQueue
import app.cadenza.remote.network.RemoteConnection
import app.cadenza.remote.network.RemoteStatusPublisher
import app.cadenza.remote.network.parsePairingInvitation
import app.cadenza.remote.playback.NowPlayingHub
import app.cadenza.remote.playback.NowPlayingSnapshot
import app.cadenza.remote.recommendation.RecommendationEngine
import app.cadenza.remote.recommendation.RecommendationFeedback
import app.cadenza.remote.recommendation.RecommendationOutcome
import app.cadenza.remote.recommendation.RecommendationPassportSigner
import app.cadenza.remote.recommendation.RecommendationTrack
import app.cadenza.remote.recommendation.newRecommendationId
import app.cadenza.remote.search.SearchHistory
import app.cadenza.remote.search.correctionFor
import app.cadenza.remote.updates.HostLanUpdate
import app.cadenza.remote.updates.RemoteUpdater
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.util.UUID

private const val SUGGEST_DELAY_MS = 180L

class RemoteModel(
    application: Application,
    internal val ioDispatcher: CoroutineDispatcher,
) : AndroidViewModel(application) {
    constructor(application: Application) : this(application, Dispatchers.IO)

    internal val app = application as CadenzaApplication

    internal val preferences = app.settings

    private val clipboardNoticeChannel = Channel<Unit>(Channel.CONFLATED)
    val clipboardNotices: Flow<Unit> = clipboardNoticeChannel.receiveAsFlow()

    internal val clipboardSync =
        ClipboardSync(
            port = AndroidClipboardPort(application),
            now = { System.currentTimeMillis() },
            newId = { UUID.randomUUID().toString() },
            localDeviceId = { mutable.value.profile?.remoteId },
            enabled = { mutable.value.clipboardSyncEnabled },
            canShare = {
                mutable.value.connected && transportMode != "ble" && "clipboard.sync" in mutable.value.capabilities
            },
            send = { clipboard -> connection?.send(Wire.frame("clipboard.sync").put("clipboard", clipboard)) },
            onCopiedFromMac = { clipboardNoticeChannel.trySend(Unit) },
            onLatest = { preview -> mutable.update { it.copy(latestClipboardPreview = preview) } },
        )

    internal val energy =
        EnergyAssessor { settings ->
            viewModelScope.launch(ioDispatcher) { EnergySettingsStore.save(preferences, settings) }
        }

    internal val energyMonitor = EnergyMonitor(app, energy::onInputs)

    val energyState get() = energy.state

    val energyProfile get() = energy.profile

    private val mediaActions = RemoteMediaActions({ mutable.value }, ::command)

    private val mediaSession = RemoteMediaSession(app, mediaActions::handle)

    private val keepAlive = PlaybackKeepAlive(app)

    private val silentKeepAlive = SilentPlaybackKeepAlive()

    private val background by lazy { BackgroundSettingsStore.load(preferences, Build.MANUFACTURER) }

    /** The active timed lyric line, used as the notification subtext. It changes only at line boundaries. */
    private val lyricSubtext = MutableStateFlow<String?>(null)

    private val lyricTicker =
        LyricBoundaryTicker(viewModelScope, SystemClock::elapsedRealtime) { index ->
            lyricSubtext.value =
                index?.let {
                    NowPlayingHub.snapshot.value
                        ?.lyrics
                        ?.lines
                        ?.getOrNull(it)
                        ?.text
                }
        }

    private val songChangeNotifier = SongChangeNotifier(app)

    val mediaToken get() = mediaSession.token

    internal val mutable = MutableStateFlow(RemoteState())

    val state = mutable.asStateFlow()

    internal val clock = ClockSync()

    internal var connection: RemoteConnection? = null

    internal var transportMode = "lan"

    internal var transportPreference = "balanced"

    internal var generation = 0

    // Set when this Remote asked the Host to check for an update itself, and counted once an automatic install is asked for.
    internal var hostUpdateCheckedAutomatically = false
    internal var hostUpdateInstalls = 0

    internal var foreground = false

    private var receiveJob: Job? = null

    internal var invitation: PairingInvitation? = null
    internal var pendingPairing: PendingPairing? = null

    internal var pairingPin: String? = null

    internal var remoteName = deviceName(application)

    internal var reconnect: Job? = null

    internal var clockJob: Job? = null

    internal var lastReceivedAt = 0L

    internal var lastHeartbeatAt = 0L

    internal var lastWarningLogged: Pair<String, Long>? = null

    internal var lastClockSentAt = 0L

    internal var lastStatusSentAt = 0L

    internal var retryDelay = 1_000L

    internal var bleFailures = 0

    internal var searchId: String? = null

    internal var correctionId: String? = null

    internal var favoriteResolveId: String? = null

    internal var favoriteResolveTimeout: Job? = null

    internal var resolvingSong: Song? = null

    internal var searchedQuery = ""

    internal var searchedScope = "catalog"

    internal var motionRequestId: String? = null

    internal var motionAssembly: MotionAssembly? = null

    internal val motionStore by lazy { MotionStore(File(app.filesDir, "motion")) }

    internal var artistMotionRequestId: String? = null

    internal var artistMotionName: String? = null

    internal var artistMotionAssembly: MotionAssembly? = null

    internal var videoPlayId: String? = null

    // Its own directory, because MotionStore keeps only the newest file it holds and the song's video must survive.
    internal val artistMotionStore by lazy { MotionStore(File(app.filesDir, "artist-motion")) }

    internal var preparationId: String? = null

    // Host may resolve a catalog identity to a concrete Music row before replying. Keep the
    // identity selected on this Remote so the action buttons do not remain disabled when that
    // resolved row carries a different metadata identity.
    internal var preparingIdentity: String? = null

    internal var searchTimeout: Job? = null

    internal var preparationTimeout: Job? = null

    internal var autoPlayId: String? = null

    internal var autoPlayTimeout: Job? = null

    internal var lyricsTimeout: Job? = null

    internal var lyricRequestId: String? = null

    internal var lyricStartedAtElapsedMs: Long? = null

    internal var lyricUserInitiated = false

    internal var motionStartedAtElapsedMs: Long? = null

    internal var discovery: HostDiscovery? = null

    private var lastDiscoveredAt = 0L

    internal val endpoints = EndpointPool()

    internal val statusPublisher = RemoteStatusPublisher(app)

    internal val pathMeasurements = PathMeasurementService()

    internal val handshake = RemoteHandshake(app, ioDispatcher) { remoteName }

    internal var activeEndpoint: LocalEndpoint? = null

    internal val bluetoothMonitor =
        BluetoothAdapterMonitor(app) {
            viewModelScope.launch {
                if (foreground && mutable.value.loaded && mutable.value.profile != null &&
                    !mutable.value.connected && !mutable.value.connecting && transportMode != "lan"
                ) {
                    connect()
                }
            }
        }

    internal val networkMonitor =
        NetworkMonitor(app) {
            viewModelScope.launch {
                if (foreground && mutable.value.loaded && mutable.value.profile != null) {
                    discovery?.close()
                    discovery = null
                    if (!mutable.value.connected) {
                        startDiscovery()
                        if (!mutable.value.connecting) connect()
                    }
                }
            }
        }

    internal var lastCachedAt = 0L

    internal var logFlush: Job? = null

    internal var suggestJob: Job? = null
    internal var suggestionId: String? = null

    internal val pending = mutableMapOf<String, PendingCommand>()

    // Browse request ID to the page key it answers, and the timeout that fails an unanswered request.
    internal val browseRequests = mutableMapOf<String, String>()

    internal val browseTimeouts = mutableMapOf<String, Job>()

    // The Host's last snapshot. The published snapshot is this one with unanswered command intents applied.
    internal var hostSnapshot: HostSnapshot? = null

    internal val frameQueue = PrioritizedFrameQueue()
    val traffic = TrafficPulses()

    // State frames are coalesced by PrioritizedFrameQueue. A conflated wakeup
    // avoids retaining one signal per network frame during transport bursts.
    internal val frameSignal = Channel<Unit>(Channel.CONFLATED)

    internal val metadata = mutableSetOf<String>()

    internal val artworkRequests = mutableSetOf<String>()

    internal val mutableState get() = mutable

    internal val updateApp get() = app
    internal val artworkDisk by lazy { ArtworkDiskCache(java.io.File(app.cacheDir, "artwork"), ARTWORK_DISK_BYTES) }

    internal val updateDispatcher get() = ioDispatcher

    internal val updateScope get() = viewModelScope

    internal val recommendationEngine by lazy {
        RecommendationEngine(RecommendationPassportSigner(application.packageName + ".recommendation"))
    }

    init {
        app.mediaAction = mediaActions::handle
        viewModelScope.launch {
            state.map { NowPlayingSnapshot.from(it, it.lockScreenMotionArtwork) }.distinctUntilChanged().collect {
                NowPlayingHub.publish(it)
            }
        }
        viewModelScope.launch { NowPlayingHub.snapshot.collect { lyricTicker.follow(it) } }
        viewModelScope.launch {
            // A Host on a newer build hands its update to this Remote over the LAN, without the internet.
            state.map { it.hostBuild to it.hostOffer }.distinctUntilChanged().collect { (hostBuild, offer) ->
                val profile = mutable.value.profile ?: return@collect
                if (hostBuild == null || hostBuild <= BuildConfig.VERSION_CODE) return@collect
                viewModelScope.launch(ioDispatcher) {
                    val token = app.vault.read("host." + profile.hostId) ?: return@launch
                    runCatching { HostLanUpdate.update(app, profile, token, hostBuild, offer) }
                        .onFailure { reportLog("warning", "update.lan", it.message.orEmpty()) }
                }
            }
        }
        viewModelScope.launch {
            combine(state.map(SessionStatus::from), lyricSubtext, app.device.screenInteractive) { status, line, interactive ->
                status.copy(lyricLine = line.takeIf { interactive })
            }.distinctUntilChanged().collect { SessionNotification(app).update(it, mediaToken) }
        }
        startSessionDismissal()
        viewModelScope.launch {
            state.map(mediaActions::sessionState).distinctUntilChanged().collect(mediaSession::update)
        }
        viewModelScope.launch {
            state.map { it.connected }.distinctUntilChanged().collectLatest { connected ->
                if (connected) {
                    mutable.update { it.copy(sessionInterrupted = false) }
                } else {
                    delay(HostLivenessPolicy.SESSION_INTERRUPTED_MS)
                    mutable.update { it.copy(sessionInterrupted = true) }
                }
            }
        }
        viewModelScope.launch {
            var previous: String? = null
            state
                .map { it.connected to it.snapshot?.current?.occurrenceId }
                .distinctUntilChanged()
                .collect { (connected, occurrence) ->
                    val before = previous
                    previous = if (connected) occurrence else null
                    if (!isSongChange(connected, before, occurrence)) return@collect
                    val value = mutable.value
                    val song = value.snapshot?.current?.song ?: return@collect
                    if (value.songChangeNotifications) {
                        songChangeNotifier.show(
                            song,
                            value.profile?.name.orEmpty(),
                            song.artworkUrl?.let { value.artwork[it] },
                        )
                    }
                }
        }
        viewModelScope.launch {
            state
                // A brief disconnect keeps the service, so the socket can come back. Only an interrupted session stops it.
                .map { it.snapshot?.playing == true && !it.sessionInterrupted }
                .distinctUntilChanged()
                .collect { active ->
                    if (!keepAlive.update(active)) reportLog("warning", "keepalive.refused", "active=$active")
                    silentKeepAlive.update(active && mutable.value.silentPlaybackKeepAlive)
                    refreshEnergyMonitoring()
                }
        }
        viewModelScope.launch { energy.profile.drop(1).collect { energyProfileChanged(it) } }
        viewModelScope.launch {
            for (ignored in frameSignal) {
                while (true) {
                    val item = frameQueue.poll() ?: break
                    traffic.received()
                    val version = item.version
                    if (version == generation) {
                        receiveJob =
                            launch {
                                try {
                                    measureComponent("frame.${item.frame.optString("type", "unknown")}") {
                                        receive(item.frame)
                                    }
                                } catch (error: CancellationException) {
                                    throw error
                                } catch (error: Exception) {
                                    if (version == generation) {
                                        showError("Could not apply Host data", error.message ?: "Reconnect and retry.")
                                        disconnect()
                                    }
                                }
                            }
                        receiveJob?.join()
                        receiveJob = null
                    }
                }
            }
        }
        viewModelScope.launch {
            try {
                val host = preferences.getString("active_host", null)
                val profile = withContext(ioDispatcher) { host?.let(app.database::profile) }
                val updates = RemoteUpdater.configuration(app)
                val staged = RemoteUpdater.staged(app)
                val cached = withContext(ioDispatcher) { profile?.let { app.database.cachedState(it.hostId) } }
                val library = withContext(ioDispatcher) { app.library.load() }
                energy.restore(withContext(ioDispatcher) { EnergySettingsStore.load(preferences) })
                val passportSequence = withContext(ioDispatcher) { app.database.latestRecommendationPassportSequence() }
                recommendationEngine.restoreSequence(passportSequence)
                remoteName = preferences.getString("client_name", null)?.takeIf { it.isNotBlank() && it.length <= 80 } ?: remoteName
                val theme =
                    ThemePreference.entries.firstOrNull { it.name == preferences.getString("theme", null) } ?: ThemePreference.SYSTEM
                hostSnapshot = cached
                mutable.update {
                    it.copy(
                        loaded = true,
                        clientName = remoteName,
                        transportMode = preferences.getString("transport_mode", "lan") ?: "lan",
                        recentSearches = SearchHistory.decode(preferences.getString("recent_searches", null)),
                        transportPreference = preferences.getString("transport_preference", "balanced") ?: "balanced",
                        songChangeNotifications = preferences.getString("song_change_notifications", "true") != "false",
                        tasteDigestOptIn = preferences.getString(TASTE_DIGEST_OPT_IN, "false") == "true",
                        volumeRockerControl = preferences.getString(VOLUME_ROCKER_CONTROL, "false") == "true",
                        clipboardSyncEnabled = preferences.getString(CLIPBOARD_SYNC_ENABLED, "true") != "false",
                        lockScreenMotionArtwork = background.lockScreenMotionArtwork,
                        silentPlaybackKeepAlive = background.silentPlaybackKeepAlive,
                        theme = theme,
                        lyricsTextSize =
                            LyricsTextSize.entries.firstOrNull { it.name == preferences.getString("lyrics_text_size", null) }
                                ?: LyricsTextSize.LARGE,
                        favorites = library.songs,
                        unreadableFavorites = library.unreadable,
                        profile = profile,
                        snapshot = cached,
                        updateConfiguration = updates,
                        stagedUpdate = staged?.absolutePath,
                    )
                }
                withContext(ioDispatcher) {
                    val last = preferences.getLong("last_maintenance", 0)
                    if (System.currentTimeMillis() - last >= 86_400_000) {
                        app.database.maintain()
                        preferences.write("last_maintenance" to System.currentTimeMillis().toString())
                    }
                }
                reloadStatistics()
                if (foreground && profile != null) {
                    startDiscovery()
                    connect()
                }
                if (BuildConfig.AUTOMATIC_UPDATES && RemoteUpdater.configuration(app).repository.isNotBlank()) {
                    checkUpdates(automatic = true)
                }
            } catch (error: Exception) {
                mutable.update { it.copy(loaded = true) }
                showError("Storage needs attention", error.message ?: "Your data was preserved. Restart Cadenza and retry.")
            }
        }
    }

    fun setForeground(visible: Boolean) {
        foreground = visible
        clipboardSync.setForeground(visible)
        if (visible) networkMonitor.start() else networkMonitor.close()
        if (visible) bluetoothMonitor.start() else bluetoothMonitor.close()
        if (visible) startDiscovery()
        if (visible && mutable.value.loaded && mutable.value.profile != null && !mutable.value.connected) connect()
        if (!visible) {
            discovery?.close()
            discovery = null
            mutable.update { it.copy(prompt = null) }
            if (!maintainBackgroundSessionInternal()) {
                endSessionStatus()
                disconnect()
            }
        }
        refreshEnergyMonitoring()
    }

    internal fun startDiscovery() {
        // A connected Remote has no use for a scan; the watchdog restarts it when the connection drops.
        if (!foreground || !mutable.value.loaded || discovery != null || mutable.value.connected) return
        discovery =
            HostDiscovery(app) { host ->
                val profile = mutable.value.profile ?: return@HostDiscovery
                val now = SystemClock.elapsedRealtime()
                if (host.hostId != profile.hostId) return@HostDiscovery
                endpoints.offer(LocalEndpoint(host.address, host.port), now)
                if (mutable.value.connected || mutable.value.connecting ||
                    now - lastDiscoveredAt < 3_000
                ) {
                    return@HostDiscovery
                }
                lastDiscoveredAt = now
                discovery?.close()
                discovery = null
                connect()
            }.also { it.start() }
    }

    fun pair(
        payload: ByteArray,
        name: String,
    ) {
        try {
            val invite = parsePairingInvitation(payload, name)
            val firstPairing = mutable.value.profile == null
            invitation = invite
            pairingPin = null
            endpoints.clear()
            remoteName = name.trim()
            if (firstPairing) {
                // Start the first session in hybrid mode so the Remote can discover
                // the Host's BLE peripheral immediately after pairing.
                transportMode = "hybrid"
                preferences.write("transport_mode" to transportMode)
                mutable.update { it.copy(transportMode = transportMode) }
            }
            connect()
        } catch (error: Exception) {
            val message = error.message ?: "Scan a current Host QR code."
            mutable.update { it.copy(connecting = false, connectionIssue = message) }
            showError("Could not scan QR", message)
        }
    }

    fun connect() {
        try {
            openConnection()
        } catch (error: Exception) {
            disconnect()
            val message = error.message ?: "Check pairing details and reconnect."
            mutable.update { it.copy(connectionIssue = message) }
            showError("Could not connect", message)
        }
    }

    fun setTransportMode(mode: String) {
        require(mode in setOf("lan", "ble", "hybrid")) { "Unsupported transport mode." }
        if (transportMode == mode) return
        transportMode = mode
        preferences.write("transport_mode" to mode)
        mutable.update { it.copy(transportMode = mode) }
        if (mutable.value.connected || mutable.value.connecting) connect()
    }

    fun reconnectWithTransport(mode: String) {
        require(mode in setOf("lan", "ble", "hybrid")) { "Unsupported transport mode." }
        if (transportMode != mode) {
            transportMode = mode
            preferences.write("transport_mode" to mode)
            mutable.update { it.copy(transportMode = mode) }
        }
        connect()
    }

    fun setTransportPreference(preference: String) {
        require(preference in setOf("latency", "host_efficiency", "remote_efficiency", "reliability", "balanced")) {
            "Unsupported transport preference."
        }
        transportPreference = preference
        preferences.write("transport_preference" to preference)
        mutable.update { it.copy(transportPreference = preference) }
        if (mutable.value.connected) publishStatus()
    }

    fun setVolumeRockerControl(enabled: Boolean) {
        mutable.update { it.copy(volumeRockerControl = enabled) }
        viewModelScope.launch(ioDispatcher) { preferences.write(VOLUME_ROCKER_CONTROL to enabled.toString()) }
    }

    fun setTasteDigestOptIn(enabled: Boolean) {
        mutable.update { it.copy(tasteDigestOptIn = enabled) }
        viewModelScope.launch(ioDispatcher) { preferences.write(TASTE_DIGEST_OPT_IN to enabled.toString()) }
    }

    fun setSongChangeNotifications(enabled: Boolean) {
        mutable.update { it.copy(songChangeNotifications = enabled) }
        viewModelScope.launch(ioDispatcher) { preferences.write("song_change_notifications" to enabled.toString()) }
    }

    fun setLockScreenMotionArtwork(enabled: Boolean) {
        mutable.update { it.copy(lockScreenMotionArtwork = enabled) }
        saveBackgroundSettings()
    }

    fun setSilentPlaybackKeepAlive(enabled: Boolean) {
        mutable.update { it.copy(silentPlaybackKeepAlive = enabled) }
        saveBackgroundSettings()
        val playing = mutable.value.connected && mutable.value.snapshot?.playing == true
        silentKeepAlive.update(enabled && playing)
    }

    private fun saveBackgroundSettings() {
        val value = mutable.value
        val settings = BackgroundSettings(value.lockScreenMotionArtwork, value.silentPlaybackKeepAlive)
        viewModelScope.launch(ioDispatcher) { BackgroundSettingsStore.save(preferences, settings) }
    }

    fun setLyricsTextSize(size: LyricsTextSize) {
        mutable.update { it.copy(lyricsTextSize = size) }
        viewModelScope.launch(ioDispatcher) { preferences.write("lyrics_text_size" to size.name) }
    }

    fun disconnect() {
        generation++
        frameQueue.clear()
        receiveJob?.cancel()
        reconnect?.cancel()
        clockJob?.cancel()
        connection?.disconnect()
        connection = null
        clock.reset()
        searchTimeout?.cancel()
        preparationTimeout?.cancel()
        preparingIdentity = null
        autoPlayTimeout?.cancel()
        autoPlayId = null
        lyricsTimeout?.cancel()
        lyricRequestId = null
        lyricStartedAtElapsedMs = null
        lyricUserInitiated = false
        motionStartedAtElapsedMs = null
        clearArtworkRequests()
        mutable.update {
            it.copy(
                connected = false,
                connecting = false,
                effectiveTransport = null,
                transportPaths = emptyList(),
                searching = false,
                preparing = false,
                autoPlayRequest = null,
                lyricsLoading = false,
            )
        }
    }

    fun search(
        query: String,
        library: Boolean,
    ) {
        if (!mutable.value.connected) return showError("Connect to Host", "Reconnect before searching.")
        reportLog("info", "search.requested", "scope=${if (library) "library" else "catalog"} chars=${query.length}")
        val recent = SearchHistory.add(mutable.value.recentSearches, query)
        mutable.update { it.copy(recentSearches = recent, correctedQuery = null, correctedResults = emptyList()) }
        viewModelScope.launch(ioDispatcher) { preferences.write("recent_searches" to SearchHistory.encode(recent)) }
        searchId?.let { connection?.send(Wire.frame("operation.cancel").put("request_id", it)) }
        correctionId?.let { connection?.send(Wire.frame("operation.cancel").put("request_id", it)) }
        correctionId = null
        searchId = id()
        searchedQuery = query.take(200)
        searchedScope = if (library) "library" else "catalog"
        val requestId = searchId
        searchTimeout?.cancel()
        mutable.update { it.copy(searching = true) }
        connection?.send(
            Wire
                .frame(
                    "search",
                ).put("request_id", searchId)
                .put("query", searchedQuery)
                .put("scope", searchedScope),
        )
        searchTimeout =
            viewModelScope.launch {
                delay(15_000)
                if (requestId == searchId && mutable.value.searching) {
                    mutable.update {
                        it.copy(searching = false, notice = Notice("Search timed out. Try again."))
                    }
                }
            }
    }

    // A search that finds no real match is retried with the known title it most likely meant, so the user sees both
    // without first tapping a suggestion.
    internal fun correctIfNeeded(songs: List<Song>) {
        val correction = correctionFor(searchedQuery, songs, knownTerms()) ?: return
        correctionId = id()
        mutable.update { it.copy(correctedQuery = correction) }
        connection?.send(
            Wire
                .frame("search")
                .put("request_id", correctionId)
                .put("query", correction.take(200))
                .put("scope", searchedScope),
        )
    }

    private fun knownTerms(): List<String> {
        val state = mutable.value
        return state.recentSearches + state.favorites.map { it.title } + state.statistics.map { it.title } + state.suggestedTerms
    }

    // Asks the Host for Apple's completions once typing pauses. Earlier answers are ignored by request identifier, so a
    // slow reply cannot replace the suggestions for what the user typed last.
    fun suggest(query: String) {
        val text = query.trim().take(200)
        suggestJob?.cancel()
        if (text.isEmpty() || !mutable.value.connected || "search.suggest" !in mutable.value.capabilities) return
        suggestJob =
            viewModelScope.launch {
                delay(SUGGEST_DELAY_MS)
                suggestionId = id()
                connection?.send(Wire.frame("search.suggest").put("request_id", suggestionId).put("query", text))
            }
    }

    fun prepare(song: Song) {
        // Music's own queue rows have no catalog or library identity the Host could resolve.
        if (song.source == "unknown") {
            mutable.update { it.copy(preparing = false, preparedSong = null) }
            return
        }
        reportLog("info", "prepare.requested", "song=${song.source}:${song.id}")
        preparationId = id()
        preparingIdentity = song.source + ":" + song.id
        val requestId = preparationId
        preparationTimeout?.cancel()
        mutable.update { it.copy(preparing = true, preparedSong = null) }
        connection?.send(
            Wire
                .frame("song.prepare")
                .put("request_id", preparationId)
                .put("song", song.identity.json())
                .put(
                    "song_metadata",
                    JSONObject()
                        .put("source", song.source)
                        .put("id", song.id)
                        .put("title", song.title)
                        .put("artist", song.artist)
                        .put("album", song.album)
                        .put("duration_ms", song.durationMs ?: JSONObject.NULL)
                        .put("artwork_url", song.artworkUrl ?: JSONObject.NULL),
                ),
        )
        preparationTimeout =
            viewModelScope.launch {
                delay(15_000)
                if (requestId == preparationId && mutable.value.preparing) {
                    preparingIdentity = null
                    mutable.update {
                        it.copy(preparing = false, notice = Notice("Music did not prepare this song. Try again."))
                    }
                }
            }
    }

    fun loadLyrics(userInitiated: Boolean = true) {
        if (mutable.value.lyricsLoading) return
        if (!mutable.value.connected) return showError("Connect to Host", "Reconnect before loading lyrics.")
        reportLog("info", "lyrics.requested", "user=$userInitiated")
        lyricRequestId = id()
        lyricStartedAtElapsedMs = SystemClock.elapsedRealtime()
        val requestId = lyricRequestId
        lyricsTimeout?.cancel()
        lyricUserInitiated = userInitiated
        mutable.update { it.copy(lyricsLoading = true) }
        connection?.send(Wire.frame("lyrics.get").put("request_id", lyricRequestId))
        lyricsTimeout =
            viewModelScope.launch {
                delay(15_000)
                if (requestId == lyricRequestId && mutable.value.lyricsLoading) {
                    recordLyricsDuration()
                    lyricUserInitiated = false
                    mutable.update {
                        it.copy(lyricsLoading = false, lyricsIssue = "Host did not return lyrics. Try again.")
                    }
                }
            }
    }

    fun savePreferences(
        name: String,
        theme: ThemePreference,
    ) {
        if (mutable.value.savingPreferences) return
        val clean = name.trim()
        if (clean.length !in 1..80 || clean.any { it.isISOControl() }) {
            showError("Check the Remote name", "Use 1 to 80 characters without control characters.")
            return
        }
        mutable.update { it.copy(savingPreferences = true) }
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { preferences.write("client_name" to clean, "theme" to theme.name) }
                val renamed = remoteName != clean
                remoteName = clean
                mutable.update { it.copy(clientName = clean, theme = theme, notice = Notice("Preferences saved")) }
                if (renamed && mutable.value.connected) connect()
            } catch (error: Exception) {
                showError("Could not save preferences", error.message ?: "Your previous settings were preserved.")
            } finally {
                mutable.update { it.copy(savingPreferences = false) }
            }
        }
    }

    fun toggleFavorite(song: Song) {
        if (mutable.value.savingFavorite) return
        // Music's own queue rows carry no identity that can be stored. A saved copy of the same song stands in for the
        // row, and a song with none is matched to the Host library first.
        val stored = if (song.source == "unknown") mutable.value.favorites.firstOrNull { it.matches(song) } else null
        if (song.source == "unknown" && stored == null) return resolveFavorite(song)
        val target = stored ?: song
        val saved = mutable.value.favorites.none { it.identity == target.identity }
        saveFavorite(target, saved)
    }

    internal fun saveFavorite(
        song: Song,
        saved: Boolean,
    ) {
        val feedback = favoriteRecommendationFeedback(song, saved)
        recommendationEngine.recordFeedback(feedback)
        sendRecommendationFeedback(feedback)
        reportLog("info", "favorite.requested", "song=${song.source}:${song.id} saved=$saved")
        mutable.update { it.copy(savingFavorite = true) }
        viewModelScope.launch {
            try {
                val library =
                    withContext(ioDispatcher) {
                        app.library.setFavorite(song, saved)
                        app.library.load()
                    }
                mutable.update {
                    it.copy(
                        favorites = library.songs,
                        unreadableFavorites = library.unreadable,
                        notice = Notice(if (saved) "Saved to Favorites" else "Removed from Favorites"),
                    )
                }
            } catch (error: Exception) {
                showError("Could not update Favorites", error.message ?: "Your saved songs were preserved.")
            } finally {
                mutable.update { it.copy(savingFavorite = false) }
            }
        }
    }

    fun command(
        action: JSONObject,
        key: String,
        song: Song? = null,
    ) {
        recordRecommendationCommand(action)
        viewModelScope.launch { sendCommand(action, key, song) }
    }

    override fun onCleared() {
        SessionNotification(app).clear()
        keepAlive.update(false)
        silentKeepAlive.update(false)
        app.mediaAction = null
        mediaSession.release()
        networkMonitor.close()
        bluetoothMonitor.close()
        energyMonitor.setActive(false)
        disconnect()
        discovery?.close()
        for (item in pending.values) item.timer.cancel()
        frameQueue.clear()
        frameSignal.close()
    }

    fun beginPairing() = beginPairingInternal()
}
