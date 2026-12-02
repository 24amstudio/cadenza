package app.cadenza.remote.model

import android.os.SystemClock
import androidx.lifecycle.viewModelScope
import app.cadenza.remote.data.HostSnapshot
import app.cadenza.remote.data.Song
import app.cadenza.remote.data.UpdateConfiguration
import app.cadenza.remote.data.Wire
import app.cadenza.remote.data.counter
import app.cadenza.remote.data.nullableString
import app.cadenza.remote.data.objects
import app.cadenza.remote.media.SessionStatus
import app.cadenza.remote.network.HostLivenessPolicy
import app.cadenza.remote.network.PathMeasurement
import app.cadenza.remote.network.WakeOnLan
import app.cadenza.remote.recommendation.RecommendationFeedback
import app.cadenza.remote.recommendation.RecommendationOutcome
import app.cadenza.remote.recommendation.RecommendationTrack
import app.cadenza.remote.recommendation.newRecommendationId
import app.cadenza.remote.updates.HostLanUpdate
import app.cadenza.remote.updates.RemoteUpdater
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.Base64

internal suspend fun RemoteModel.receive(frame: JSONObject) {
    lastReceivedAt = SystemClock.elapsedRealtime()
    when (frame.getString("type")) {
        "session.status" -> applySessionStatus(frame.getJSONObject("status"))
        "recommendation.result" -> applyRecommendationResult(frame)
        "host.update.status" -> applyHostUpdateStatus(frame)
        "pair.challenge" -> receivePairChallenge(frame)
        "auth.challenge" -> respondToAuthenticationChallenge(frame)
        "clipboard.sync" -> clipboardSync.receive(frame.optJSONObject("clipboard"))
        "heartbeat" -> {
            if (frame.optString("host_epoch") == mutable.value.snapshot?.hostEpoch) {
                lastHeartbeatAt = lastReceivedAt
            } else {
                connection?.send(Wire.frame("state.get").put("request_id", id()))
            }
        }
        "welcome" -> welcome(frame.getJSONObject("welcome"))
        "state" -> applyState(frame.getJSONObject("snapshot"))
        "clock" -> {
            val sample = frame.getJSONObject("clock")
            val sentAt = sample.getLong("sent_at_remote_ms")
            val measuredRtt = (SystemClock.elapsedRealtime() - sentAt).coerceAtLeast(0)
            pathMeasurements.record(
                PathMeasurement(
                    transport = if (transportMode == "ble") "ble" else "lan",
                    rttMs = measuredRtt,
                    lossPercent = 0.0,
                    energyPercentPerHour = null,
                    confidence = "low",
                    sampleAgeMs = SystemClock.elapsedRealtime(),
                ),
            )
            clock.observe(
                sample.counter("sent_at_remote_ms"),
                sample.counter("received_at_host_ms"),
                sample.counter("sent_at_host_ms"),
                SystemClock.elapsedRealtime(),
            )
            mutable.update {
                it.copy(clockUncertaintyMs = clock.uncertaintyMs.takeIf { clock.ready }, linkRoundTripMs = clock.roundTripMs)
            }
        }
        "search.result" -> {
            val requestId = frame.nullableString("request_id")
            when {
                requestId == null -> Unit
                requestId == searchId -> {
                    searchTimeout?.cancel()
                    val songs = frame.getJSONArray("songs").objects().map(Wire::song)
                    mutable.update { it.copy(results = songs, searching = false) }
                    correctIfNeeded(songs)
                }
                requestId == favoriteResolveId -> applyFavoriteMatches(frame.getJSONArray("songs").objects().map(Wire::song))
                requestId == autoPlayId -> resolveAutoPlay(frame.getJSONArray("songs").objects().map(Wire::song))
                requestId == correctionId -> {
                    val songs = frame.getJSONArray("songs").objects().map(Wire::song)
                    mutable.update { it.copy(correctedResults = songs) }
                }
            }
        }
        "search.suggestions" ->
            if (frame.nullableString("request_id") == suggestionId) {
                val terms = frame.optJSONArray("terms")?.let { items -> (0 until items.length()).map { items.getString(it) } }
                val songs = frame.optJSONArray("songs")?.objects()?.map(Wire::song)
                mutable.update { it.copy(suggestedTerms = terms.orEmpty(), suggestedSongs = songs.orEmpty()) }
            }
        "song.ready" ->
            if (frame.nullableString("request_id") == preparationId) {
                preparationTimeout?.cancel()
                val song = frame.getJSONObject("song")
                val prepared = preparingIdentity ?: (song.getString("source") + ":" + song.getString("id"))
                preparingIdentity = null
                mutable.update { it.copy(preparing = false, preparedSong = prepared) }
                autoPlayPrepared(prepared)
            }
        "lyrics" -> {
            val document = Wire.lyrics(frame.getJSONObject("lyrics"))
            if (document.occurrenceId ==
                mutable.value.snapshot
                    ?.current
                    ?.occurrenceId
            ) {
                val notify = lyricUserInitiated && mutable.value.lyricsLoading
                recordLyricsDuration()
                lyricUserInitiated = false
                lyricsTimeout?.cancel()
                mutable.update {
                    it.copy(
                        lyrics = document,
                        lyricDelayMs = document.userOffsetMs,
                        lyricsLoading = false,
                        lyricsIssue = document.issue,
                        notice = if (notify) Notice("Music lyrics received") else it.notice,
                    )
                }
            }
        }
        "artwork" -> applyArtworkFrame(frame)
        "motion.chunk" -> applyMotionChunk(frame)
        "motion.unavailable" -> motionUnavailable(frame)
        "artist.motion.chunk" -> applyArtistMotionChunk(frame)
        "artist.motion.unavailable" -> artistMotionUnavailable(frame)
        "video.started" -> videoStarted(frame)
        "artwork.unavailable" -> frame.nullableString("artwork_url")?.let(::releaseArtwork)
        "analytics.credit" -> applyCredit(frame)
        "lyrics.unavailable" ->
            if (frame.nullableString("occurrence_id") ==
                mutable.value.snapshot
                    ?.current
                    ?.occurrenceId
            ) {
                if (lyricUserInitiated &&
                    mutable.value.lyricsLoading
                ) {
                    showError("Lyrics unavailable", frame.optString("message", "Open Music's lyrics pane and retry."))
                }
                recordLyricsDuration()
                lyricUserInitiated = false
                lyricsTimeout?.cancel()
                mutable.update {
                    it.copy(
                        lyricsLoading = false,
                        lyricsIssue = frame.optString("message", "Lyrics are unavailable."),
                    )
                }
            }
        "browse.result" -> applyBrowseResult(frame)
        "command.result" -> commandResultInternal(frame)
        "error" -> if (!commandRefusedInternal(frame)) operationErrorInternal(frame)
        "operation.started" -> Unit
        else -> Unit
    }
}

internal suspend fun RemoteModel.welcome(value: JSONObject) {
    require(value.getInt("protocol_major") == 1) { "Update Host and Remote to compatible versions." }
    val invite = invitation
    val previous = mutable.value.profile
    val profile = hostProfileFromWelcome(value, activeEndpoint, invite, previous)
    val discoveryKey = pendingPairing?.derived?.discoveryKey
    val token =
        if (pendingPairing != null) {
            require(value.nullableString("token") == null) { "Host sent an unsealed pairing credential." }
            requireNotNull(openSealedToken(value)) { "Host did not seal the pairing credential." }
        } else {
            value.nullableString("token")
        }
    withContext(ioDispatcher) {
        if (token != null) app.vault.save("host." + profile.hostId, token)
        discoveryKey?.let { app.vault.save("discovery." + profile.hostId, Base64.getEncoder().encodeToString(it)) }
        app.database.saveProfile(profile)
        value.nullableString("mac_address")?.takeIf { WakeOnLan.isValidAddress(it) }?.let {
            preferences.write("host_mac." + profile.hostId to it)
        }
        preferences.write("active_host" to profile.hostId, "client_name" to remoteName)
    }
    invitation = null
    pairingPin = null
    activeEndpoint?.let { endpoints.succeeded(it, SystemClock.elapsedRealtime()) }
    discovery?.close()
    discovery = null
    offerWifiShare()
    retryDelay = 1_000
    bleFailures = 0
    metadata.clear()
    val release = value.getJSONObject("updates")
    val updates = UpdateConfiguration(release.optString("repository"), release.optString("public_key_spki_base64"))
    try {
        RemoteUpdater.acceptConfiguration(app, updates)
    } catch (
        error: Exception,
    ) {
        showError("Check the update source", error.message ?: "Verify the release key in Cadenza Host.")
    }
    mutable.update {
        it.copy(
            profile = profile,
            clientName = remoteName,
            connected = true,
            hostUpdate = null,
            hostVersion = value.nullableString("host_version"),
            hostBuild = if (value.has("host_build")) value.getLong("host_build") else null,
            hostOffer = value.optJSONObject("update_manifest")?.let { runCatching { HostLanUpdate.offerFrom(it) }.getOrNull() },
            capabilities =
                value
                    .optJSONArray("capabilities")
                    ?.let { items ->
                        (0 until items.length()).map { items.getString(it) }.toSet()
                    }.orEmpty(),
            connecting = false,
            connectionIssue = null,
            updateConfiguration = RemoteUpdater.configuration(app),
        )
    }
    clipboardSync.onConnected()
    reconcileVersions()
    if (invite != null && transportMode == "hybrid") {
        val hello = handshake.frame(invite = null, profile = profile, secureAuthentication = transportMode != "lan")
        hello.put("request_id", id())
        connection?.send(hello)
    }
    scheduleLogFlush()
    publishStatus()
    mutable.value.snapshot
        ?.current
        ?.occurrenceId
        ?.let { requestMotion(it) }
    if ("remote.configure" in mutable.value.capabilities) {
        connection?.send(
            Wire
                .frame("remote.configure")
                .put("request_id", id())
                .put("name", remoteName)
                .put("heartbeat", true),
        )
    }
    if ("recommendations.cree" in mutable.value.capabilities) {
        sendRecommendationPassport()
        requestRecommendation()
    }
    clockJob?.cancel()
    val session = generation
    clockJob =
        viewModelScope.launch {
            repeat(5) {
                pingClock()
                delay(40)
            }
            // Replies to the first pings can wait behind the writes that follow the welcome, so the first samples often
            // exceed the round-trip bound. Ping on a short interval until three samples are accepted.
            var bootstrapPings = 0
            while (!clock.ready && bootstrapPings < CLOCK_BOOTSTRAP_PINGS) {
                delay(CLOCK_BOOTSTRAP_INTERVAL_MS)
                bootstrapPings += 1
                pingClock()
            }
            while (true) {
                delay(5_000)
                val profile = energy.profile.value
                if (SystemClock.elapsedRealtime() - lastStatusSentAt >= profile.statusIntervalMs) publishStatus()
                if (SystemClock.elapsedRealtime() - lastReceivedAt > HostLivenessPolicy.silenceLimitMs(transportMode)) {
                    connectionClosed(session, "The Host stopped responding. Reconnecting…")
                    return@launch
                }
                // The loop wakes every 5 s, so a 5 s interval pings on each wake and longer ones skip wakes.
                val sinceClock = SystemClock.elapsedRealtime() - lastClockSentAt
                if ((mutable.value.snapshot?.playing == true && sinceClock >= profile.clockPingMs - CLOCK_PING_SLACK_MS) ||
                    sinceClock >= 30_000
                ) {
                    pingClock()
                }
            }
        }
    reloadStatistics()
    if (RemoteUpdater.due(app)) checkUpdates(automatic = true)
    val outstanding = withContext(ioDispatcher) { app.database.pending(profile) }
    for ((frame, key) in outstanding) {
        val commandId = frame.getString("command_id")
        // A restored seek has no trustworthy Host time, so it waits for the status answer instead of being predicted.
        if (!pending.containsKey(commandId)) trackPending(frame, key, optimisticIntent(frame, profile.remoteId, null, null))
        queryRequest(commandId)
    }
}

internal suspend fun RemoteModel.applyState(value: JSONObject) {
    val snapshot = enrichArtwork(Wire.snapshot(value))
    require(snapshot.hostId == mutable.value.profile?.hostId) { "Host identity did not match this pairing." }
    val previous = hostSnapshot
    if (previous?.hostEpoch == snapshot.hostEpoch && snapshot.sequence <= previous.sequence) return
    hostSnapshot = snapshot
    if (previous != null && previous.hostEpoch != snapshot.hostEpoch) clock.reset()
    val changedSong = snapshot.current?.occurrenceId != previous?.current?.occurrenceId
    if (changedSong || previous?.revision != snapshot.revision || SystemClock.elapsedRealtime() - lastCachedAt >= 5_000) {
        withContext(ioDispatcher) { app.database.saveState(snapshot.hostId, value) }
        lastCachedAt = SystemClock.elapsedRealtime()
        requestRecommendation()
    }
    mutable.update {
        it.copy(
            snapshot = snapshot.withOptimisticIntents(optimisticIntents()),
            lastStateAt = SystemClock.elapsedRealtime(),
            lyrics = if (changedSong) null else it.lyrics,
            lyricDelayMs = if (changedSong) 0 else it.lyricDelayMs,
            lyricsIssue = if (changedSong) null else it.lyricsIssue,
            lyricsLoading = if (changedSong) false else it.lyricsLoading,
            motion = if (changedSong) null else it.motion,
        )
    }
    snapshot.current
        ?.song
        ?.artworkUrl
        ?.let(::requestArtwork)
    if (changedSong) snapshot.current?.occurrenceId?.let { requestMotion(it) }
    if (!foreground && !snapshot.playing) {
        endSessionStatus()
    }
    // This set only prevents duplicate catalog writes during one session. Keep
    // it bounded so a long-running Remote does not retain every song ever seen.
    if (metadata.size > 512) metadata.clear()
    val songs = snapshot.queue.map { it.song } + listOfNotNull(snapshot.current?.song)
    val new = songs.filter { metadata.add(it.source + ":" + it.id) }
    if (new.isNotEmpty()) withContext(ioDispatcher) { app.database.remember(snapshot.hostId, new) }
}

internal fun RemoteModel.enrichArtwork(snapshot: HostSnapshot): HostSnapshot = mutable.value.enrichArtwork(snapshot)

internal suspend fun RemoteModel.applyCredit(frame: JSONObject) {
    val host = mutable.value.profile?.hostId ?: return
    if (frame.optInt("play_count_delta", 0) == 1) {
        val song = frame.getJSONObject("song")
        val track = RecommendationTrack(song.getString("source"), song.getString("id"))
        val feedback = qualifiedRecommendationFeedback(frame, track)
        recommendationEngine.recordFeedback(feedback)
        sendRecommendationFeedback(feedback)
    }
    val cursor =
        withContext(ioDispatcher) {
            frame.optJSONObject("song_metadata")?.let { app.database.remember(host, listOf(Wire.song(it))) }
            app.database.applyCredit(host, frame)
        }
    connection?.send(Wire.frame("analytics.ack").put("sequence", cursor))
    reloadStatistics()
}

internal fun favoriteRecommendationFeedback(
    song: Song,
    saved: Boolean,
): RecommendationFeedback =
    RecommendationFeedback(
        recommendationId = newRecommendationId(),
        outcome = if (saved) RecommendationOutcome.FAVORITE else RecommendationOutcome.QUEUE_REMOVAL,
        track = RecommendationTrack(song.source, song.id, song.artist, song.album),
    )

private fun qualifiedRecommendationFeedback(
    frame: JSONObject,
    track: RecommendationTrack,
): RecommendationFeedback =
    RecommendationFeedback(
        recommendationId = frame.optString("recommendation_id", newRecommendationId()),
        outcome = RecommendationOutcome.QUALIFIED_PLAY,
        track = track,
        positionMs = frame.optLong("played_ms_delta", 0),
    )

private const val CLOCK_PING_SLACK_MS = 500L
private const val CLOCK_BOOTSTRAP_INTERVAL_MS = 300L
private const val CLOCK_BOOTSTRAP_PINGS = 20
