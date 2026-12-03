import Foundation

extension HostModel {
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
