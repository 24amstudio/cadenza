import Foundation

extension QueueCoordinator {
    func hostControl(_ kind: String) async throws {
        try await hostControl(CommandAction(kind: kind))
    }

    func hostControl(_ action: CommandAction) async throws {
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        preparationToken = nil
        primingLyrics = false
        defer {
            locked = false
            publish()
        }
        try flushCredits()
        try await readState(includeQueue: false, refreshQuality: false)
        lastObservation = nil
        let before = lastStatus
        let deadline = monotonicMs() + 3_000
        let dispatchedAt = monotonicMs()
        let first = try await music.control(action, deadline: deadline)
        try await confirmTransport(
            action, before: before, first: first, dispatchedAt: dispatchedAt, deadline: deadline)
    }

    func hostPlay(_ song: Song) async throws {
        guard song.mediaType != .musicVideo else {
            throw CadenzaError.failure("unsupported_media", "Music video playback is not available here.")
        }
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        let token = identifier()
        preparationToken = token
        primingLyrics = false
        defer {
            preparationToken = nil
            locked = false
            publish()
        }
        try flushCredits()
        try await music.prepare(song) { [weak self] in self?.preparationToken == token }
        let deadline = monotonicMs() + 6_000
        try await music.accessibility.playSelectedSong(song, deadline: deadline)
        let status: MusicStatus
        do {
            status = try await confirmedClientSong(song, deadline: deadline)
        } catch {
            try? await readState(deadline: monotonicMs() + 1_500, includeQueue: false, refreshQuality: false)
            throw error
        }
        try await readState(
            deadline: deadline, includeQueue: false, status: status, refreshQuality: false)
        let state = try snapshot()
        guard state.playing, state.current?.song.title == song.title, state.current?.song.artist == song.artist else {
            throw CadenzaError.failure("outcome_unknown", "Music has not confirmed this song is playing.")
        }
    }

    func hostEnqueue(_ song: Song, next: Bool) async throws {
        try await hostQueueRequest(song, next: next)
    }

    func hostRemove(_ token: String) async throws {
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        primingLyrics = false
        preparationToken = nil
        defer {
            locked = false
            publish()
        }
        let deadline = monotonicMs() + 8_000
        try flushCredits()
        try await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
        guard synchronized, let row = nativeRows.first(where: { $0.token == token }) else {
            throw CadenzaError.failure("missing_request", "This song is no longer in Music's queue.")
        }
        let expected = nativeRows.filter { $0.token != token }.map(\.token)
        do {
            try await music.accessibility.remove(row, deadline: deadline)
        } catch {
            let remaining = try? await waitForQueue(deadline: deadline) { $0.map(\.token) == expected }
            guard remaining != nil else { throw error }
        }
        _ = try await waitForQueue(deadline: deadline) { $0.map(\.token) == expected }
        if let entry = bindings[token] { try store.remove(entry) }
        try await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
    }

    func hostMove(_ token: String, before anchorToken: String?) async throws {
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        primingLyrics = false
        preparationToken = nil
        defer {
            locked = false
            publish()
        }
        let deadline = monotonicMs() + 8_000
        try flushCredits()
        try await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
        guard synchronized,
            let source = nativeRows.first(where: { $0.token == token }),
            source.token != anchorToken,
            anchorToken == nil || nativeRows.contains(where: { $0.token == anchorToken })
        else {
            throw CadenzaError.failure("missing_request", "Review Music's queue before moving this song.")
        }
        var expected = nativeRows.filter { $0.token != token }
        let index = anchorToken.flatMap { anchor in expected.firstIndex { $0.token == anchor } } ?? expected.endIndex
        expected.insert(source, at: index)
        let expectedKeys = Self.rowKeys(expected)
        let anchor = anchorToken.flatMap { id in nativeRows.first { $0.token == id } }
        try await music.accessibility.move(source, before: anchor, deadline: deadline) { [music] in
            (try? music.accessibility.rows(deadline: min(deadline, monotonicMs() + 800))).map(Self.rowKeys)
                == expectedKeys
        }
        _ = try await waitForQueue(deadline: deadline) { Self.rowKeys($0) == expectedKeys }
        try await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
    }

    private func hostQueueRequest(_ song: Song, next: Bool) async throws {
        guard song.mediaType != .musicVideo else {
            throw CadenzaError.failure("unsupported_media", "Music videos cannot be added to the queue.")
        }
        guard !busy else { throw CadenzaError.failure("busy", "Wait for the current Music action to finish.") }
        locked = true
        let preparation = identifier()
        preparationToken = preparation
        primingLyrics = false
        defer {
            preparationToken = nil
            locked = false
            publish()
        }
        try flushCredits()
        try await readState(includeQueue: true, refreshQuality: false)
        guard synchronized else {
            throw CadenzaError.failure(
                "native_queue_unavailable", issue ?? "Music's queue has not been read yet. Try again in a moment.")
        }
        let before = nativeRows
        try await music.prepare(song) { [weak self] in self?.preparationToken == preparation }
        let deadline = monotonicMs() + 12_000
        try await music.accessibility.append(song, deadline: deadline, next: next)
        let after = try await waitForQueue(deadline: deadline) { rows in
            let added = next ? rows.first : rows.last
            let remainder = next ? Array(rows.dropFirst()) : Array(rows.dropLast())
            return rows.count == before.count + 1
                && remainder.map(\.token) == before.map(\.token)
                && added?.title == song.title && added?.artist == song.artist
        }
        guard let added = next ? after.first : after.last else {
            throw CadenzaError.failure("outcome_unknown", "Music has not confirmed the added song.")
        }
        let entryId = identifier()
        do {
            try store.database.transaction {
                try store.insert(song, owner: nil, id: entryId, confirmed: false)
                try store.database.run(
                    "UPDATE queue_entries SET native_token=?,native_confirmed=1 WHERE entry_id=?",
                    [.text(added.token), .text(entryId)])
            }
        } catch {
            try? await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
            throw CadenzaError.failure(
                "outcome_unknown",
                "Music added the song, but Cadenza Host could not save the request. "
                    + error.localizedDescription)
        }
        bindHostRequest(token: added.token, entryId: entryId)
        try await readState(deadline: deadline, includeQueue: true, refreshQuality: false)
        guard synchronized else {
            throw CadenzaError.failure("outcome_unknown", issue ?? "Music's queue change is not synchronized.")
        }
    }

    private func confirmedClientSong(_ song: Song, deadline: Int64) async throws -> MusicStatus {
        var last: MusicStatus?
        repeat {
            let status = try await music.status(deadline: deadline)
            last = status
            if status.playing, status.song?.title == song.title, status.song?.artist == song.artist { return status }
            try await Task.sleep(for: .milliseconds(120))
        } while monotonicMs() < deadline
        if let last, last.song?.title == song.title, last.song?.artist == song.artist {
            throw CadenzaError.failure("outcome_unknown", "Music selected the song but has not confirmed playback.")
        }
        throw CadenzaError.failure("outcome_unknown", "Music has not confirmed the selected song is playing.")
    }
}
