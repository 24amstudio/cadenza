import Foundation

extension QueueCoordinator {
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

}
