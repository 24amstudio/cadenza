import Foundation

enum HostClientSearchScope: String, CaseIterable, Identifiable {
    case catalog
    case library

    var id: Self { self }

    var title: String {
        switch self {
        case .catalog: "Apple Music"
        case .library: "Library"
        }
    }
}

struct HostClientQueueItem: Identifiable {
    let id: String
    let token: String
    let song: Song
    let requesterName: String
}

extension HostModel {
    var clientQueue: [HostClientQueueItem] {
        guard let entries = snapshot?.queue else { return [] }
        let rows = service?.queue.nativeRows ?? []
        return entries.enumerated().map { index, entry in
            let token =
                rows.indices.contains(index)
                ? rows[index].token
                : entry.id.hasPrefix("mac-") ? String(entry.id.dropFirst(4)) : entry.id
            return HostClientQueueItem(
                id: entry.id, token: token, song: entry.song, requesterName: entry.requesterName)
        }
    }

    func searchClient() {
        let query = String(clientQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        clientQuery = query
        clientSearchTask?.cancel()
        clientSearchTask = nil
        clientSearchGeneration += 1
        let generation = clientSearchGeneration
        guard !query.isEmpty else {
            clientResults = []
            clientSearchMessage = "Search for a song, artist, or album."
            clientSearching = false
            return
        }
        guard let service else {
            clientResults = []
            clientSearchMessage = "Start Cadenza Host before searching."
            clientSearching = false
            return
        }
        let scope = clientScope
        clientSearching = true
        clientResults = []
        clientSearchMessage = nil
        clientSearchTask = Task { @MainActor [weak self] in
            do {
                let songs: [Song]
                if scope == .catalog {
                    songs = try await service.catalog.search(query, videos: false)
                } else {
                    songs = try await service.music.librarySearch(query)
                }
                guard let self, !Task.isCancelled, self.clientSearchGeneration == generation else { return }
                self.clientResults = songs.filter { $0.mediaType != .musicVideo }
                self.clientSearchMessage = songs.isEmpty ? "No songs found for \(query)." : nil
                self.clientSearching = false
            } catch {
                guard let self, !Task.isCancelled, self.clientSearchGeneration == generation else { return }
                self.clientSearchMessage = error.localizedDescription
                self.clientSearching = false
            }
        }
    }

    func playClientSong(_ song: Song) {
        runClientAction(song, success: "Now playing \(song.title).") { service in
            try await service.queue.hostPlay(song)
        }
    }

    func playClientSongNext(_ song: Song) {
        runClientAction(song, success: "Playing next: \(song.title).") { service in
            try await service.queue.hostEnqueue(song, next: true)
        }
    }

    func enqueueClientSong(_ song: Song) {
        runClientAction(song, success: "Added \(song.title) to Music's queue.") { service in
            try await service.queue.hostEnqueue(song, next: false)
        }
    }

    func favoriteClientSong(_ song: Song) {
        guard song.source == "library" else { return }
        runClientAction(song, success: "Added \(song.title) to Apple Music Favorites.") { service in
            try await service.music.setFavorite(song.identity, favorite: true)
        }
    }

    func favoriteCurrentSong() {
        guard let song = snapshot?.current?.song else { return }
        favoriteClientSong(song)
    }

    func removeClientQueueItem(_ token: String) {
        guard !controlling, let service else { return }
        controlling = true
        Task { @MainActor [weak self] in
            defer { self?.controlling = false }
            do {
                try await service.queue.hostRemove(token)
                self?.notify("Removed song from Music's queue.")
            } catch {
                self?.showError("Song could not be removed", error.localizedDescription)
            }
        }
    }

    func moveClientQueueItem(_ token: String, to targetIndex: Int) {
        guard !controlling, let service else { return }
        controlling = true
        let items = clientQueue.filter { $0.token != token }
        let index = min(max(targetIndex, 0), items.count)
        let anchor = index < items.count ? items[index].token : nil
        Task { @MainActor [weak self] in
            defer { self?.controlling = false }
            do {
                try await service.queue.hostMove(token, before: anchor)
                self?.notify("Music's queue updated.")
            } catch {
                self?.showError("Song could not be moved", error.localizedDescription)
            }
        }
    }

    func controlClient(_ action: CommandAction) {
        guard !controlling, let service else { return }
        controlling = true
        Task { @MainActor [weak self] in
            defer { self?.controlling = false }
            do {
                try await service.queue.hostControl(action)
            } catch {
                self?.showError("Music did not confirm the action", error.localizedDescription)
            }
        }
    }

    private func runClientAction(
        _ song: Song,
        success: String,
        operation: @escaping @MainActor (HostService) async throws -> Void
    ) {
        guard !controlling, let service else { return }
        controlling = true
        Task { @MainActor [weak self] in
            defer { self?.controlling = false }
            do {
                try await operation(service)
                self?.notify(success)
            } catch {
                self?.showError("Music did not confirm the action", error.localizedDescription)
            }
        }
    }
}
