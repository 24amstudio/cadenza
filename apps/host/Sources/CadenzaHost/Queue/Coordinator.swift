import Foundation

@MainActor
final class QueueCoordinator {
    let store: HostStore
    let music: MusicBridge
    let catalog: Catalog
    let journal: CommandJournal
    var onSnapshot: ((HostSnapshot) -> Void)?
    var onCredits: (() -> Void)?
    var onIssue: ((String) -> Void)?
    var logger: HostLogger?
    // Stores Music's artwork for an occurrence and returns its local address, or nil when Music has none.
    var currentArtwork: ((String) async throws -> String?)?
    /// Sing's output delay. Remote positions are shifted by it; Music's own clock drives every decision.
    var playbackDelayMs: @MainActor () -> Int64 = { 0 }
    /// Called before a playback command reaches Music. Sing interrupts on some kinds, and the stage fans out on all.
    var onTransportDispatched: @MainActor (CommandAction) -> Void = { _ in }
    private var loggedIssue: String?
    var connectedRemoteIds: () -> Set<String> = { [] }
    private(set) var nativeRows: [NativeQueueRow] = []
    // Music's AutoPlay list, shown for information. It plays after the queue and is never changed by Cadenza.
    private(set) var autoPlay: [NativeQueueRow] = []
    // An enqueue takes a moment to appear in Music. A request younger than this is never cancelled as missing.
    static let unboundGraceMs: Int64 = 60_000
    private(set) var bindings: [String: String] = [:]
    private var current: CurrentPlayback?
    private(set) var lastStatus: MusicStatus?
    // Music's clock reading at the previous poll, on the Host's monotonic timeline.
    private var lastObservation: Int64?
    // Polling is slow while Music is playing, so a sample pair this far apart still counts as continuous listening.
    static let maximumSampleGapMs: Int64 = 8_000
    // The audio badge and AutoMix state are read through Accessibility, which is costly and only Remotes show it.
    private static let qualityIntervalMs: Int64 = 10_000
    private var needsPublish = false
    private var sequence: Int64 = 0
    private(set) var synchronized = false
    // Queue state is trusted only after an explicit read, so a fresh coordinator never reports an unread queue as synced.
    private(set) var queueVerified = false
    var queuePolicy = QueueReadPolicy()
    private(set) var queuePid: pid_t?
    private(set) var lastQueueReadAt: Int64?
    // Why Music's queue is unverified, shown only while it is. A healthy session never has one.
    private var queueUnreadReason: String?
    private(set) var issue: String?
    private var publishIssueReported = false
    private var locked = false
    private var draining = false
    private var waiting: [QueuedCommand] = []
    private var activeCommand: (String, String)?
    private var lastQuality = "unknown"
    private var lastMixing: Bool?
    private var observedIncomingTitle: String?
    private var lastQualityAt: Int64 = 0
    private var forcedEntry: String?
    private var primingLyrics = false
    private var pendingPlaybackMs: Int64 = 0
    private var pendingPlaybackOccurrence: String?
    private var preparationToken: String?
    private var artworkTask: Task<Void, Never>?
    private(set) var knownSongs: [SongIdentity: Song] = [:]

    private struct QueuedCommand {
        let frame: Frame
        let actor: String
        let continuation: CheckedContinuation<Frame, Error>
    }

    var busy: Bool { locked || draining || !waiting.isEmpty }
    var commandsIdle: Bool { activeCommand == nil && waiting.isEmpty }
    var isPlaying: Bool { lastStatus?.playing == true }
    var nativeAssignments: [String: String] { bindings }

    func commandQueued(_ commandId: String, actor: String) -> Bool {
        (activeCommand?.0 == actor && activeCommand?.1 == commandId)
            || waiting.contains { $0.actor == actor && $0.frame.commandId == commandId }
    }

    init(store: HostStore, music: MusicBridge, catalog: Catalog) {
        self.store = store
        self.music = music
        self.catalog = catalog
        journal = CommandJournal(store: store)
    }

    func remember(_ songs: [Song]) {
        if knownSongs.count > 1_000 { knownSongs.removeAll(keepingCapacity: true) }
        for song in songs where song.mediaType != .musicVideo { knownSongs[song.identity] = song }
    }

    // The map is bounded and cleared when full, while a Remote may still hold a song as prepared. Resolving the
    // identity again keeps a request from failing on a song that Music or the catalog still has.
    private func knownOrResolved(_ identity: SongIdentity) async throws -> Song {
        if let known = knownSongs[identity] { return known }
        let song =
            identity.source == "library"
            ? try await music.resolve(identity)
            : try await catalog.resolve(identity)
        remember([song])
        if song.identity != identity { knownSongs[identity] = song }
        return song
    }

    /// Reads Music's state. `hintedAt` is the Host time of the change notification that asked for this read. A state
    /// sampled after that moment already shows the change, so a command's own notification does not cost a second read.
    func refresh(hintedAt: Int64? = nil) async {
        // A background read holds the lock for a full Music round trip, so it yields to queued and running commands.
        guard !busy else { return }
        if let hintedAt, let sampled = lastStatus?.sampledAtMs, sampled >= hintedAt { return }
        locked = true
        defer { locked = false }
        do { try await readState(includeQueue: needsStaleRequestSettlement(), background: true) } catch {
            synchronized = false
            issue = error.localizedDescription
            if current?.requestedBy != nil {
                do { try store.recordObservationGap() } catch {
                    issue =
                        (issue ?? "Music could not be read.") + " The observation gap could not be saved: "
                        + error.localizedDescription
                }
            }
            lastObservation = nil
        }
        publish()
    }

    /// Reads Music's state and brings the coordinator in line with it. `status` is a state a caller already read, which
    /// saves a second Music process. Commands skip the Accessibility quality read, which their deadlines cannot afford.
    private func readState(
        deadline: Int64? = nil, includeQueue: Bool = true, background: Bool = false,
        status prefetched: MusicStatus? = nil, refreshQuality: Bool = true
    ) async throws {
        let status: MusicStatus
        if let prefetched { status = prefetched } else { status = try await music.status(deadline: deadline) }
        let now = monotonicMs()
        // The position describes the moment Music read it, which the bridge has dated. Older scripts fall back to now.
        let sampledAt = status.sampledAtMs ?? now
        if primingLyrics && status.song?.identity != lastStatus?.song?.identity { primingLyrics = false }
        // A relaunched Music has a queue Cadenza has not read, whatever it read from the previous process.
        let pid = music.accessibility.musicProcessId
        if pid != queuePid {
            queuePid = pid
            queueVerified = false
            queueUnreadReason = nil
            lastQueueReadAt = nil
        }
        var readQueue = includeQueue
        var openPanel = true
        if background, !includeQueue, !primingLyrics {
            switch backgroundQueueDecision(status: status, now: now) {
            case .skip: break
            case .read:
                readQueue = true
                openPanel = false
            case .openPanelThenRead: readQueue = true
            case .blocked(let message): queueUnreadReason = message
            }
        }
        let readNativeNow = readQueue && !primingLyrics
        var freshRead = false
        let nativeRead: Result<[NativeQueueRow], Error>
        if !readNativeNow {
            // Background refreshes keep the last queue read. Each edit reads the queue again after it runs and fails if the
            // result does not match, so a change made in Music while the list is closed cannot be applied silently.
            nativeRead = .success(nativeRows)
        } else {
            lastQueueReadAt = now
            do {
                let rows = try await readNativeQueue(
                    deadline: deadline ?? monotonicMs() + (openPanel ? 4_000 : 1_500), openPanel: openPanel)
                nativeRead = .success(rows)
                autoPlay = (try? music.accessibility.autoPlayRows(deadline: monotonicMs() + 1_500)) ?? []
                freshRead = true
                queueVerified = true
                queueUnreadReason = nil
            } catch {
                if background && queueVerified {
                    // A slow Accessibility answer in the background must not flip a verified queue to a warning.
                    nativeRead = .success(nativeRows)
                } else {
                    nativeRead = .failure(error)
                    autoPlay = []
                    queueVerified = false
                    queueUnreadReason = error.localizedDescription
                }
            }
        }
        let observed = (try? nativeRead.get()) ?? nativeRows
        guard observed.count <= 256, Set(observed.map(\.token)).count == observed.count else {
            throw CadenzaError.failure(
                "native_queue_unavailable", "The native queue is too large or has ambiguous row identities.")
        }
        let pending = try store.pending()
        if bindings.isEmpty {
            for row in pending {
                if let token = row["native_token"]?.string,
                    let native = observed.first(where: { $0.token == token }),
                    native.title == row["title"]?.string, native.artist == row["artist"]?.string,
                    let id = row["entry_id"]?.string
                {
                    bindings[token] = id
                }
            }
        }
        // Music changes a row's token when it redraws the row. A request whose token disappeared follows its row by title
        // and artist, so the redraw is not mistaken for a change made outside Cadenza Host.
        for (token, id) in bindings where !observed.contains(where: { $0.token == token }) {
            guard let record = try store.entry(id), let title = record["title"]?.string,
                let artist = record["artist"]?.string,
                let match = observed.first(where: {
                    $0.title == title && $0.artist == artist && bindings[$0.token] == nil
                })
            else { continue }
            bindings.removeValue(forKey: token)
            bindings[match.token] = id
        }
        let missing = nativeRows.filter { old in !observed.contains { $0.token == old.token } }
        for native in observed {
            if let id = bindings[native.token], let entry = try store.entry(id),
                native.title != entry["title"]?.string || native.artist != entry["artist"]?.string
            {
                bindings.removeValue(forKey: native.token)
            }
        }
        let songChanged =
            status.song?.identity != lastStatus?.song?.identity
            || status.song?.title != lastStatus?.song?.title
            || status.song?.artist != lastStatus?.song?.artist
            || (status.positionMs + 1_500 < (lastStatus?.positionMs ?? 0) && !missing.isEmpty)
            || (forcedEntry != nil && missing.contains { bindings[$0.token] == forcedEntry })
        if songChanged {
            if let song = status.song {
                CrashCapture.setActiveTrack("\(song.title) — \(song.artist) (live radio: \(status.isLiveRadio))")
                logger?.log(
                    .info, category: "playback", action: "song.changed", "Music is playing \(song.title)",
                    metadata: [
                        "song": song.source + ":" + song.id, "artist": song.artist, "state": status.state,
                        "position_ms": String(status.positionMs),
                    ])
            }
            lastQuality = "unknown"
            lastMixing = nil
            observedIncomingTitle = nil
            lastQualityAt = 0
        }
        if songChanged || !status.playing { try flushCredits() }
        if current == nil, lastStatus == nil, let song = status.song {
            let state = try store.database.query("SELECT current_occurrence_id,current_native_id FROM host_state").first
            if state?["current_native_id"]?.string == song.id,
                let occurrence = state?["current_occurrence_id"]?.string,
                let row = try store.database.query("SELECT * FROM queue_entries WHERE state='current'").first,
                row["title"]?.string == song.title, row["artist"]?.string == song.artist
            {
                current = CurrentPlayback(
                    occurrenceId: occurrence, entryId: row["entry_id"]?.string,
                    requestedBy: row["requested_by"]?.string,
                    requesterName: try store.remoteName(row["requested_by"]?.string), song: store.song(row),
                    positionMs: status.positionMs, sampledAtHostMs: sampledAt, isLiveRadio: status.isLiveRadio
                )
                if let current { requestArtwork(for: current.song, occurrenceId: occurrence) }
            }
        }
        // A song that changes is scored for the Remote that requested it, by how far it played.
        if songChanged, let finished = current, let owner = finished.requestedBy,
            let signal = TasteSignal.ending(
                positionMs: finished.positionMs, durationMs: finished.song.durationMs, isLiveRadio: finished.isLiveRadio
            )
        {
            writeTaste(signal, song: finished.song, actor: owner)
        }
        if let song = status.song, status.state != "stopped", current == nil || songChanged {
            var entry: String?
            if missing.count == 1, let removed = missing.first,
                removed.token == nativeRows.first?.token, removed.title == song.title,
                removed.artist == song.artist
            {
                entry = bindings[removed.token]
            }
            let stored = try entry.flatMap { try store.entry($0) }
            let actual = stored.map(store.song) ?? song
            let occurrence = try store.beginOccurrence(entryId: entry, song: actual)
            if entry != nil, let owner = stored?["requested_by"]?.string {
                writeTaste(.promotion, song: actual, actor: owner)
            }
            current = CurrentPlayback(
                occurrenceId: occurrence, entryId: entry, requestedBy: stored?["requested_by"]?.string,
                requesterName: try store.remoteName(stored?["requested_by"]?.string),
                song: actual, positionMs: status.positionMs, sampledAtHostMs: sampledAt, isLiveRadio: status.isLiveRadio
            )
            try store.database.run("UPDATE host_state SET current_native_id=?", [.text(song.id)])
            lastObservation = nil
            forcedEntry = nil
            requestArtwork(for: actual, occurrenceId: occurrence)
        }
        if status.song == nil || status.state == "stopped" {
            if current != nil {
                try store.database.transaction {
                    try store.database.run("UPDATE queue_entries SET state='completed' WHERE state='current'")
                    try store.database.run("UPDATE host_state SET current_occurrence_id=NULL,current_native_id=NULL")
                    try store.bump()
                }
            }
            current = nil
            lastObservation = nil
        }
        if let occurrence = current?.occurrenceId, let last = lastObservation, let previous = lastStatus,
            status.playing, previous.playing, !songChanged
        {
            // Both ends are the moments Music read its position, so a slow script does not skew the comparison.
            let elapsed = sampledAt - last
            let progress = status.positionMs - previous.positionMs
            if elapsed > Self.maximumSampleGapMs { try store.recordObservationGap() }
            if elapsed > 0 && elapsed <= Self.maximumSampleGapMs && progress > 0 && abs(progress - elapsed) <= 350 {
                if pendingPlaybackOccurrence != occurrence { try flushCredits() }
                pendingPlaybackOccurrence = occurrence
                pendingPlaybackMs += min(elapsed, progress)
                let counted =
                    try store.database.query(
                        "SELECT counted FROM playback_sessions WHERE occurrence_id=?", [.text(occurrence)]
                    ).first?["counted"]?.integer == 1
                if !counted || pendingPlaybackMs >= 5_000 { try flushCredits() }
            }
        }
        for removed in missing {
            if let id = bindings.removeValue(forKey: removed.token), id != current?.entryId { try store.remove(id) }
        }
        // A saved request with no Music row and no visible row it could be is no longer in Music's queue. Cancelling it
        // here stops it blocking every request until someone reconciles by hand.
        if freshRead, activeCommand == nil, waiting.isEmpty {
            _ = try settleUnboundRequests(observed: observed)
        }
        let unresolved = try store.pending().contains { entry in
            guard let id = entry["entry_id"]?.string else { return true }
            return !observed.contains { bindings[$0.token] == id }
        }
        let externalRows = observed.contains { bindings[$0.token] == nil }
        if observed.map(\.token) != nativeRows.map(\.token) {
            try store.reorder(observed.compactMap { bindings[$0.token] })
            try store.bump()
        }
        nativeRows = observed
        if case .failure(let error) = nativeRead {
            synchronized = false
            issue = error.localizedDescription
        } else if externalRows {
            synchronized = false
            issue =
                "Music's Playing Next queue changed outside Cadenza Host. "
                + "Review the queue before requesting another action."
        } else {
            synchronized = queueVerified && !unresolved
            if !queueVerified {
                issue = queueUnreadReason
            } else {
                issue =
                    unresolved ? "Some saved requests cannot be matched to Music. Reconcile them in Cadenza Host." : nil
            }
        }
        if refreshQuality, now - lastQualityAt > Self.qualityIntervalMs, !connectedRemoteIds().isEmpty,
            let title = status.song?.title
        {
            let badgeTier = music.accessibility.quality(currentTitle: title)
            // A tier badge always wins. The file kind names the codec only when Music shows no badge.
            let quality =
                badgeTier == "unknown" ? MusicQuality.tier(forFileKind: status.fileKind) ?? badgeTier : badgeTier
            if quality != lastQuality {
                logger?.log(
                    .info, category: "playback", action: "quality.changed", "Music audio quality is \(quality)",
                    metadata: ["quality": quality, "song": title])
            }
            lastQuality = quality
            let mixing = music.accessibility.mixing(currentTitle: title)
            lastMixing = mixing.active
            observedIncomingTitle = mixing.incomingTitle
            lastQualityAt = now
        }
        current?.positionMs = status.positionMs
        current?.sampledAtHostMs = sampledAt
        lastStatus = status
        lastObservation = sampledAt
    }

    private func requestArtwork(for song: Song, occurrenceId: String) {
        artworkTask?.cancel()
        guard song.artworkUrl == nil else { return }
        artworkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Music's artwork is the track that is playing, so it comes first. A catalog match is the fallback.
            var artworkUrl = try? await currentArtwork?(occurrenceId)
            if artworkUrl == nil { artworkUrl = await catalogArtwork(for: song) }
            guard let artworkUrl, !Task.isCancelled, current?.occurrenceId == occurrenceId else { return }
            current?.song.artworkUrl = artworkUrl
            publish()
        }
    }

    private func catalogArtwork(for song: Song) async -> String? {
        let query = String((song.title + " " + song.artist).prefix(200))
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let match = try? await catalog.search(query).first(where: {
            $0.artworkUrl != nil
                && $0.title.compare(song.title, options: .caseInsensitive) == .orderedSame
                && $0.artist.compare(song.artist, options: .caseInsensitive) == .orderedSame
        })
        return match?.artworkUrl
    }

    func snapshot() throws -> HostSnapshot {
        var queue: [QueueEntry] = []
        let snapshotHostTime = monotonicMs()
        var remaining = current?.song.durationMs.map { max(0, $0 - (current?.positionMs ?? 0)) }
        if current == nil { remaining = 0 }
        for row in nativeRows {
            let entry = try bindings[row.token].flatMap { try store.entry($0) }
            let song =
                entry.map(store.song) ?? Song(source: "unknown", id: row.token, title: row.title, artist: row.artist)
            let estimateStatus: String
            if !synchronized {
                estimateStatus = "unsynchronized"
            } else if remaining == nil {
                estimateStatus = "unknown_duration"
            } else {
                estimateStatus = lastStatus?.playing == true ? "known" : "paused"
            }
            queue.append(
                QueueEntry(
                    id: entry?["entry_id"]?.string ?? "mac-\(row.token)",
                    requestedBy: entry?["requested_by"]?.string,
                    requesterName: try store.remoteName(entry?["requested_by"]?.string), song: song,
                    estimatedWaitMs: remaining,
                    estimatedStartHostMs: remaining.map { snapshotHostTime + $0 },
                    estimateStatus: estimateStatus
                ))
            if let value = remaining, let duration = song.durationMs, duration <= Wire.maximumCounter - value {
                remaining = value + duration
            } else {
                remaining = nil
            }
        }
        let incomingMatches = queue.filter { $0.song.title == observedIncomingTitle }
        let incoming = lastMixing == true && incomingMatches.count == 1 ? incomingMatches.first?.song : nil
        return HostSnapshot(
            hostId: store.hostId, hostEpoch: store.epoch, revision: try store.revision,
            sequence: sequence, hostTimeMs: snapshotHostTime, allowCrossRemoteEdits: try store.crossEdits,
            playing: lastStatus?.playing ?? false, volume: lastStatus?.volume ?? 0,
            current: current, queue: queue, totalRemainingMs: remaining,
            quality: lastQuality,
            incoming: incoming, mixing: lastMixing,
            synchronized: synchronized, issue: issue,
            observationGap: try store.database.query("SELECT observation_gap FROM host_state").first?[
                "observation_gap"]?.integer == 1,
            autoPlay: autoPlay.prefix(AutoPlayItem.shownLimit).map { AutoPlayItem(title: $0.title, artist: $0.artist) },
            shuffle: lastStatus?.shuffle ?? false, repeat: lastStatus?.repeat ?? "off",
            audioOutputs: AudioOutputs.remoteVisible(AudioOutputs.current())
        )
    }

    func publish() {
        needsPublish = false
        sequence += 1
        // Only changes are written. A steady state is already visible in the snapshot the Remotes receive.
        if issue != loggedIssue {
            loggedIssue = issue
            logger?.log(
                issue == nil ? .info : .warning, category: "queue", action: "queue.state",
                issue ?? "Queue is synchronized with Music", metadata: ["synchronized": String(synchronized)])
        }
        do {
            onSnapshot?(try snapshot())
            publishIssueReported = false
        } catch {
            issue = error.localizedDescription
            if !publishIssueReported {
                publishIssueReported = true
                onIssue?("Cadenza Host could not publish the current playback state: " + error.localizedDescription)
            }
        }
    }

    func execute(_ command: Frame, actor: String) async throws -> Frame {
        return try await withCheckedThrowingContinuation { continuation in
            guard waiting.count < 16 else {
                continuation.resume(
                    throwing: CadenzaError.failure("busy", "The command queue is full. Retry with current state."))
                return
            }
            waiting.append(QueuedCommand(frame: command, actor: actor, continuation: continuation))
            if !draining {
                draining = true
                Task { @MainActor [weak self] in await self?.drain() }
            }
        }
    }

    private func drain() async {
        defer { draining = false }
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            activeCommand = (next.actor, next.frame.commandId ?? "")
            while locked && monotonicMs() < (next.frame.expiresAtHostMs ?? 0) {
                try? await Task.sleep(for: .milliseconds(5))
            }
            do { next.continuation.resume(returning: try await perform(next.frame, actor: next.actor)) } catch {
                next.continuation.resume(throwing: error)
            }
            activeCommand = nil
            // Queued after the result, so the Remote reads its outcome before the larger state frame.
            if needsPublish { Task { @MainActor [weak self] in self?.publishPending() } }
        }
    }

    /// Publishes the snapshot a finished command left unsent. Safe to call when there is nothing to send.
    func publishPending() {
        guard needsPublish else { return }
        needsPublish = false
        publish()
    }

    private func perform(_ command: Frame, actor: String) async throws -> Frame {
        if let previous = try journal.previous(command, actor: actor) { return previous }
        guard monotonicMs() < (command.expiresAtHostMs ?? 0) else {
            throw CadenzaError.failure("expired", "The command expired while waiting for dispatch.")
        }
        guard !locked else {
            throw CadenzaError.failure("busy", "Music is processing another action. Retry using the latest queue.")
        }
        guard var action = command.action, let deadline = command.expiresAtHostMs else {
            throw CadenzaError.failure("invalid_command", "Invalid control action.")
        }
        locked = true
        defer {
            locked = false
            // The result reaches the Remote first. The snapshot follows once drain has handed the result over.
            needsPublish = true
        }
        if action.kind.hasPrefix("library.") || action.kind == "audio.selectOutput" {
            return try await performHostWrite(command, action: action, actor: actor)
        }
        primingLyrics = false
        preparationToken = nil
        let isQueueAction = action.kind.hasPrefix("queue.")
        // Transport actions are checked against the cached state and dispatched at once. Reading Music before dispatch,
        // let alone walking its queue through Accessibility, would spend the Remote's ~900 ms deadline before Music
        // heard the request. The state is read after dispatch instead, inside the Host's verification budget.
        // A queue command can arrive before the first explicit queue read completes. Refresh that baseline here so
        // Play Now does not stay blocked behind a stale unsynchronized snapshot; external changes still leave the
        // coordinator unsynchronized and are rejected below.
        if isQueueAction || lastStatus == nil {
            try await readState(
                deadline: deadline, includeQueue: isQueueAction && !synchronized, refreshQuality: false)
        }
        let before = lastStatus
        let target = action.entryId ?? current?.entryId
        if let occurrence = action.occurrenceId, occurrence != current?.occurrenceId {
            throw CadenzaError.failure("stale_occurrence", "The current song changed.")
        }
        if action.kind == "queue.play_now" {
            guard action.occurrenceId == current?.occurrenceId else {
                throw CadenzaError.failure("stale_occurrence", "The current song changed.")
            }
            guard current == nil || current?.requestedBy != nil else {
                throw CadenzaError.failure("forbidden", "Cadenza Host playback stays under Host control.")
            }
            for native in nativeRows {
                let owner = try bindings[native.token].flatMap { try store.entry($0)?["requested_by"]?.string }
                if try owner == nil || (owner != actor && !store.crossEdits) {
                    throw CadenzaError.failure("forbidden", "Play Now would jump ahead of another person's request.")
                }
            }
        }
        try store.authorize(actor: actor, command: command, entryId: target)
        guard !action.kind.hasPrefix("queue.") || synchronized else {
            throw CadenzaError.failure("native_queue_unavailable", issue ?? "Reconcile Music's native queue first.")
        }
        // Music ignores these requests while no song is loaded, so dispatching one could never be confirmed.
        if ["queue.enqueue", "queue.play_next"].contains(action.kind), current == nil {
            throw CadenzaError.failure(
                "native_queue_unavailable", "Start playback before adding to the queue. Music has no current song.")
        }
        var plannedEntry: String?
        if ["queue.enqueue", "queue.play_now", "queue.play_next"].contains(action.kind) {
            guard let identity = action.song else {
                throw CadenzaError.failure("song_not_ready", "Search for and select the song first.")
            }
            let song = try await knownOrResolved(identity)
            let id = identifier()
            let plan = String(decoding: try JSONSerialization.data(withJSONObject: ["entry_id": id]), as: UTF8.self)
            try store.database.transaction {
                try store.insert(song, owner: actor, id: id, confirmed: false)
                try journal.prepare(command, actor: actor, plan: plan)
            }
            plannedEntry = id
        } else {
            try journal.prepare(command, actor: actor, plan: nil)
        }
        var dispatched = false
        // Dispatch is recorded before the first native input, so a failure after this point is reported as unconfirmed.
        let beforeEffect: @MainActor () async throws -> Void = {
            guard !dispatched else { return }
            try self.store.authorize(actor: actor, command: command, entryId: target)
            try self.journal.dispatched(command, actor: actor)
            dispatched = true
        }
        do {
            if let identity = action.song, let song = knownSongs[identity] {
                if let reason = try await music.accessibility.preparationIssue(
                    song, deadline: max(deadline, monotonicMs() + 2_500))
                {
                    throw CadenzaError.failure(
                        "song_not_ready", "Prepare this exact song again before requesting playback. " + reason)
                }
            }
            try store.authorize(actor: actor, command: command, entryId: target)
            // The Remote's deadline gates dispatch. A dispatched action gets a Host budget to finish and be verified, so a
            // slow read after dispatch cannot report an action Music already applied as unconfirmed. Queue edits take
            // seconds and get the longer budget. Shuffle and repeat are set and read back by separate Music scripts, and
            // each script start takes about a second on a busy Mac, so they also get it. The Remote settles either by
            // querying the command.
            let nativeDeadline =
                action.kind.hasPrefix("queue.") || ["playback.shuffle", "playback.repeat"].contains(action.kind)
                ? max(deadline, monotonicMs() + 6_000) : max(deadline, monotonicMs() + 2_000)
            // Remote positions are on the delayed timeline. Music must seek to the position its audio is at.
            if action.kind == "playback.seek", let position = action.positionMs {
                action.positionMs = position + playbackDelayMs()
            }
            if isQueueAction {
                try await editQueue(
                    action, actor: actor, deadline: nativeDeadline, plannedEntry: plannedEntry,
                    beforeEffect: beforeEffect)
                try await readState(deadline: nativeDeadline, includeQueue: true, refreshQuality: false)
                try verifyQueueAction(action, expectedEntry: plannedEntry)
            } else {
                try flushCredits()
                lastObservation = nil
                try await beforeEffect()
                onTransportDispatched(action)
                let dispatchedAt = monotonicMs()
                let immediate = try await music.control(action, deadline: deadline)
                try await confirmTransport(
                    action, before: before, first: immediate, dispatchedAt: dispatchedAt, deadline: nativeDeadline)
            }
            if let signal = TasteSignal(commandKind: action.kind) {
                recordTaste(signal, identity: action.song, actor: actor)
            }
            let result = try journal.result(command, outcome: "applied")
            try journal.finish(command, actor: actor, result: result)
            return result
        } catch {
            let code = (error as? CadenzaError)?.code ?? "music_unavailable"
            let failure = CommandFailure(dispatched: dispatched, code: code)
            if !dispatched, let plannedEntry { try store.remove(plannedEntry) }
            let result = try journal.result(
                command, outcome: failure.outcome, code: failure.code,
                message: dispatched
                    ? "Music may have accepted this action. Check its original outcome before retrying. "
                        + error.localizedDescription : error.localizedDescription
            )
            try journal.finish(command, actor: actor, result: result)
            if dispatched {
                synchronized = false
                issue = "A native action is unconfirmed. Reconcile the queue before retrying."
            }
            return result
        }
    }

    /// Library write-back and audio output changes do not touch the queue or playback, so they have no queue read-back.
    /// Their receipt records what the Mac acknowledged. A failure after the change was attempted is unconfirmed.
    private func performHostWrite(_ command: Frame, action: CommandAction, actor: String) async throws -> Frame {
        do {
            if action.kind == "audio.selectOutput", let uid = action.output {
                guard AudioOutputs.select(uid) else {
                    throw CadenzaError.failure("output_unavailable", "That audio output is not connected.")
                }
                guard AudioOutputs.defaultUID() == uid else {
                    throw CadenzaError.failure("outcome_unknown", "The host has not confirmed the new audio output.")
                }
            } else if action.kind == "library.favorite", let song = action.song, let favorite = action.enabled {
                try await music.setFavorite(song, favorite: favorite)
            } else if let name = action.name, let songs = action.songs {
                _ = try await music.addToPlaylist(named: name, songs)
            } else {
                throw CadenzaError.failure("invalid_command", "Invalid library request.")
            }
            let result = try journal.result(command, outcome: "applied")
            try journal.finish(command, actor: actor, result: result)
            return result
        } catch {
            let code = (error as? CadenzaError)?.code ?? "music_unavailable"
            let rejectedBeforeMusic = [
                "library_only", "playlist_name", "playlist_tracks", "invalid_command", "output_unavailable",
            ].contains(
                code)
            let failure = CommandFailure(dispatched: !rejectedBeforeMusic, code: code)
            let result = try journal.result(
                command, outcome: failure.outcome, code: failure.code, message: error.localizedDescription)
            try journal.finish(command, actor: actor, result: result)
            return result
        }
    }

    private func verifyQueueAction(_ action: CommandAction, expectedEntry: String?) throws {
        guard let status = lastStatus else {
            throw CadenzaError.failure("outcome_unknown", "Music state could not be confirmed.")
        }
        guard action.kind != "queue.play_now" || (current?.entryId == expectedEntry && status.playing) else {
            throw CadenzaError.failure("outcome_unknown", "Music has not confirmed the requested playback state.")
        }
    }

    /// Waits for Music to show a transport action, reading its state again for as long as the budget allows. The state
    /// that confirms the action is then taken in, so the snapshot shows what Music reports.
    private func confirmTransport(
        _ action: CommandAction, before: MusicStatus?, first: MusicStatus?, dispatchedAt: Int64, deadline: Int64
    ) async throws {
        let outcome = await TransportConfirmation.awaitConfirmation(
            action, before: before, first: first, dispatchedAtMs: dispatchedAt, deadline: deadline,
            read: { [music] in try await music.status(deadline: deadline) })
        guard let status = outcome.confirmed else {
            if let last = outcome.last { try? await readState(deadline: deadline, includeQueue: false, status: last) }
            throw CadenzaError.failure("outcome_unknown", "Music has not confirmed the requested playback state.")
        }
        // A skip may have consumed a request, which only Music's queue shows. Without saved requests there is none.
        let changedSong = action.kind == "playback.skip" || action.kind == "playback.previous"
        try await readState(
            deadline: deadline, includeQueue: changedSong && !nativeRows.isEmpty, status: status,
            refreshQuality: false)
    }

    private func editQueue(
        _ action: CommandAction, actor: String, deadline: Int64, plannedEntry: String?,
        beforeEffect: @MainActor () async throws -> Void
    ) async throws {
        // The request was checked against the cached queue revision. The native queue is read again after the edit, so
        // a change in Music is still caught before the result is reported.
        let before = nativeRows
        switch action.kind {
        case "queue.enqueue", "queue.play_now", "queue.play_next":
            guard let identity = action.song, let song = knownSongs[identity] else {
                throw CadenzaError.failure("song_not_ready", "Search for the song and prepare it before adding it.")
            }
            let immediate = action.kind == "queue.play_now"
            let insertNext = immediate || action.kind == "queue.play_next"
            try await beforeEffect()
            try await music.accessibility.append(song, deadline: deadline, next: insertNext)
            let after = try await waitForQueue(deadline: deadline) { rows in
                let added = insertNext ? rows.first : rows.last
                let remainder = insertNext ? Array(rows.dropFirst()) : Array(rows.dropLast())
                return rows.count == before.count + 1
                    && remainder.map(\.token) == before.map(\.token)
                    && added?.title == song.title && added?.artist == song.artist
            }
            guard let added = insertNext ? after.first : after.last else {
                throw CadenzaError.failure("outcome_unknown", "Music did not expose the added request.")
            }
            guard let id = plannedEntry else {
                throw CadenzaError.failure("storage", "The durable request intent is missing.")
            }
            try store.database.transaction {
                try store.database.run(
                    "UPDATE queue_entries SET native_token=?,native_confirmed=1 WHERE entry_id=?",
                    [.text(added.token), .text(id)])
                try store.bump()
            }
            bindings[added.token] = id
            nativeRows = after
            if insertNext { try store.reorder(after.compactMap { bindings[$0.token] }) }
            if immediate {
                forcedEntry = id
                let expected = Self.rowKeys(before)
                // Music redraws the list after the insert, so the row is read again to click its current element.
                let target =
                    (try? music.accessibility.rows(deadline: monotonicMs() + 800))?.first {
                        $0.title == added.title
                    } ?? added
                try await music.accessibility.play(
                    target, deadline: deadline,
                    skipToNext: { [music] in
                        // Next track does not always land on the queued row. Resume only when Music reports the
                        // requested song, so a different track that Music had loaded is never started.
                        try await music.skipToNext(deadline: deadline)
                        let status = try await music.status(deadline: deadline)
                        guard status.song?.title == added.title, !status.playing else { return }
                        try await music.resume(deadline: deadline)
                    },
                    confirmed: { [music] in
                        (try? music.accessibility.rows(deadline: monotonicMs() + 800)).map(Self.rowKeys) == expected
                    })
                _ = try await waitForQueue(deadline: deadline) { Self.rowKeys($0) == expected }
            }
        case "queue.remove":
            guard let entry = action.entryId, try nativeRow(for: entry, in: before) != nil else {
                throw CadenzaError.failure("missing_request", "The request is no longer in Music's queue.")
            }
            try await beforeEffect()
            // Music redraws its list, so the request is found again in a fresh read before it is removed.
            let fresh = try await readNativeQueue(deadline: deadline)
            guard let current = try nativeRow(for: entry, in: fresh) else {
                throw CadenzaError.failure("native_queue_unavailable", "The request is no longer in Music's queue.")
            }
            do {
                try await music.accessibility.remove(current, deadline: deadline)
            } catch {
                // A context menu can open after its wait has ended, so the queue decides whether the removal happened.
                let after = try await readNativeQueue(deadline: deadline)
                guard try nativeRow(for: entry, in: after) == nil else { throw error }
            }
            let remaining = fresh.filter { $0.token != current.token }.map { "\($0.title)|\($0.artist)" }
            _ = try await waitForQueue(deadline: deadline) { $0.map { "\($0.title)|\($0.artist)" } == remaining }
            try store.remove(entry)
            bindings = bindings.filter { $0.value != entry }
            try store.bump()
        case "queue.move":
            try await move(action, rows: before, actor: actor, deadline: deadline, beforeEffect: beforeEffect)
        default: throw CadenzaError.failure("invalid_command", "Unknown queue action.")
        }
    }

    // A row's token changes when Music redraws it, so a request is matched by its binding, or else by its title and artist.
    private func nativeRow(for entry: String, in rows: [NativeQueueRow]) throws -> NativeQueueRow? {
        if let bound = rows.first(where: { bindings[$0.token] == entry }) { return bound }
        guard let record = try store.entry(entry), let title = record["title"]?.string,
            let artist = record["artist"]?.string
        else { return nil }
        return rows.first { $0.title == title && $0.artist == artist }
    }

    private func move(
        _ action: CommandAction, rows: [NativeQueueRow], actor: String, deadline: Int64,
        beforeEffect: @MainActor () async throws -> Void
    ) async throws {
        guard let entry = action.entryId, let row = try nativeRow(for: entry, in: rows) else {
            throw CadenzaError.failure("missing_request", "The queue request is unavailable.")
        }
        let anchor = try action.beforeEntryId.flatMap { try nativeRow(for: $0, in: rows) }
        var desired = rows.filter { $0.token != row.token }
        let index = anchor.flatMap { target in desired.firstIndex { $0.token == target.token } } ?? desired.count
        desired.insert(row, at: index)
        let original = rows.firstIndex { $0.token == row.token } ?? index
        for crossed in rows[min(original, index)...max(original, index)] where crossed.token != row.token {
            let owner = try bindings[crossed.token].flatMap { try store.entry($0)?["requested_by"]?.string }
            if try owner == nil || (owner != actor && !store.crossEdits) {
                throw CadenzaError.failure("forbidden", "This move would cross a protected request.")
            }
        }
        try await beforeEffect()
        // Music redraws its list, so the request and its anchor are found again in a fresh read before the move.
        let fresh = try await readNativeQueue(deadline: deadline)
        guard let current = try nativeRow(for: entry, in: fresh) else {
            throw CadenzaError.failure("native_queue_unavailable", "The request is no longer in Music's queue.")
        }
        let freshAnchor = try action.beforeEntryId.flatMap { try nativeRow(for: $0, in: fresh) }
        var expected = fresh.filter { $0.token != current.token }
        let freshIndex =
            freshAnchor.flatMap { target in expected.firstIndex { $0.token == target.token } } ?? expected.count
        expected.insert(current, at: freshIndex)
        let expectedKeys = expected.map { "\($0.title)|\($0.artist)" }
        try await music.accessibility.move(current, before: freshAnchor, deadline: deadline) { [music] in
            (try? music.accessibility.rows(deadline: monotonicMs() + 800))?.map { "\($0.title)|\($0.artist)" }
                == expectedKeys
        }
        _ = try await waitForQueue(deadline: deadline) { $0.map { "\($0.title)|\($0.artist)" } == expectedKeys }
        // The read that follows the action rebinds the rows to their requests and keeps the stored order in step.
        try store.bump()
    }

    func prepare(_ identity: SongIdentity, metadata: Song? = nil) async throws {
        guard activeCommand == nil, waiting.isEmpty else {
            throw CadenzaError.failure(
                "busy", "Music is processing a control action. Prepare the song again in a moment.")
        }
        let token = identifier()
        preparationToken = token
        let song: Song
        if identity.source == "library" {
            do {
                song = try await music.resolve(identity)
            } catch let error as CadenzaError where ["not_found", "music_unavailable"].contains(error.code) {
                // The Remote's copy of a library song can outlive the persistent ID Music gave it. The song is found
                // again by its own details, and only a match for the identity the Remote asked for is accepted.
                guard let metadata, metadata.identity == identity,
                    let replacement = try await librarySong(matching: metadata)
                else {
                    throw CadenzaError.failure("not_found", "This song is no longer in your Music library.")
                }
                song = replacement
            }
        } else if let known = knownSongs[identity] {
            song = known
        } else {
            song = try await catalog.resolve(identity)
        }
        remember([song])
        if song.identity != identity { knownSongs[identity] = song }
        guard preparationToken == token, activeCommand == nil, waiting.isEmpty else {
            throw CadenzaError.failure("busy", "Another Music action took priority. Prepare this song again.")
        }
        try await music.prepare(song) { [weak self] in self?.preparationToken == token }
        // Queue controls need the queue read once, so the Remote can enable them as soon as the song is prepared.
        try? await readState(deadline: monotonicMs() + 4_000, includeQueue: true)
        // readState updates the coordinator's baseline but does not broadcast it. Publish here so the Remote receives
        // the synchronized queue revision together with the song.ready response.
        publish()
    }

    /// The library song whose title and artist, and album when the Remote knows it, are those of `metadata`.
    func librarySong(matching metadata: Song) async throws -> Song? {
        let query = "\(metadata.title) \(metadata.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        func same(_ left: String, _ right: String) -> Bool {
            left.compare(right, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return try await music.librarySearch(query).first {
            same($0.title, metadata.title) && same($0.artist, metadata.artist)
                && (metadata.album.isEmpty || same($0.album, metadata.album))
        }
    }

    func flushCredits() throws {
        guard let occurrence = pendingPlaybackOccurrence, pendingPlaybackMs > 0 else { return }
        try store.observe(occurrence: occurrence, milliseconds: pendingPlaybackMs, listeners: connectedRemoteIds())
        pendingPlaybackMs = 0
        pendingPlaybackOccurrence = nil
        onCredits?()
    }

    /// Opens Music's Lyrics panel so Music can fetch the song's lyrics. It runs only while Music is already in front,
    /// because reopening Playing Next would otherwise bring Music forward over the user's work.
    func primeLyrics(occurrence: String) async throws {
        guard !busy, current?.occurrenceId == occurrence, music.accessibility.isFrontmost else { return }
        primingLyrics = true
        do {
            try music.accessibility.showLyrics(deadline: monotonicMs() + 500)
            try await Task.sleep(for: .milliseconds(800))
        } catch {
            primingLyrics = false
            throw error
        }
        if primingLyrics {
            defer { primingLyrics = false }
            guard music.accessibility.isFrontmost else { return }
            _ = try? await readNativeQueue(deadline: monotonicMs() + 2_000)
        }
    }

    func reconcile(_ assignments: [String: String], discardMissing: Bool) throws {
        guard !busy else { throw CadenzaError.failure("busy", "Wait for Music's current action before reconciling.") }
        let rows = try music.accessibility.rows(deadline: monotonicMs() + 4_000)
        guard Set(assignments.values).count == assignments.count else {
            throw CadenzaError.failure("invalid_state", "Each saved request can be assigned only once.")
        }
        try store.database.transaction {
            let missing = try store.pending().compactMap { $0["entry_id"]?.string }.filter {
                !assignments.values.contains($0)
            }
            guard discardMissing || missing.isEmpty else {
                throw CadenzaError.failure(
                    "invalid_state", "Assign every saved request or explicitly cancel missing requests.")
            }
            for id in missing { try store.remove(id) }
            for (token, id) in assignments {
                guard let row = rows.first(where: { $0.token == token }),
                    let saved = try store.entry(id), saved["state"]?.string == "pending",
                    row.title == saved["title"]?.string, row.artist == saved["artist"]?.string
                else {
                    throw CadenzaError.failure(
                        "invalid_state", "The selected native row does not match the saved song.")
                }
                try store.database.run(
                    "UPDATE queue_entries SET native_token=?,native_confirmed=1 WHERE entry_id=?",
                    [.text(token), .text(id)])
            }
            try store.bump()
        }
        bindings = assignments
        nativeRows = rows
        try store.reorder(rows.compactMap { assignments[$0.token] })
        try journal.reconcileQueue(assignments: Set(assignments.values))
        queueVerified = true
        queueUnreadReason = nil
        synchronized = true
        issue = nil
        publish()
    }

    func hostControl(_ kind: String) async throws {
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        preparationToken = nil
        primingLyrics = false
        defer {
            locked = false
            publish()
        }
        try flushCredits()
        lastObservation = nil
        try await music.control(CommandAction(kind: kind), deadline: monotonicMs() + 1_000)
        try await readState()
    }
}
