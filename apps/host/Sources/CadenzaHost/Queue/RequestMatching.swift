import Foundation

// Pairs Music's visible rows with saved requests. A pair is made only when the song occurs once on each side. When Music
// shows identical songs, the choice belongs to a person, because a request must never be credited to the wrong row.
enum RequestMatching {
    struct Candidate: Equatable {
        let id: String
        let title: String
        let artist: String
    }

    static func uniquePairs(rows: [Candidate], requests: [Candidate]) -> [String: String] {
        var pairs: [String: String] = [:]
        for row in rows {
            let rowPeers = rows.filter { isSameSong($0, row) }
            let requestPeers = requests.filter { isSameSong($0, row) }
            guard rowPeers.count == 1, requestPeers.count == 1, let request = requestPeers.first else { continue }
            pairs[row.id] = request.id
        }
        return pairs
    }

    static func isSameSong(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        lhs.title == rhs.title && lhs.artist == rhs.artist
    }
}

/// A saved request that no Music row is bound to. `candidates` are the unbound rows for the same song, which is more than
/// one when Music lists identical songs.
struct UnmatchedRequest: Identifiable {
    struct Candidate: Identifiable {
        let token: String
        let position: Int
        var id: String { token }
    }

    let id: String
    let title: String
    let artist: String
    let requesterName: String
    let candidates: [Candidate]
}

extension QueueCoordinator {
    func adoptUniqueMatches(observed: [NativeQueueRow]) throws {
        let rows = observed.filter { bindings[$0.token] == nil }.map {
            RequestMatching.Candidate(id: $0.token, title: $0.title, artist: $0.artist)
        }
        let requests = try unboundRequestRows().compactMap { row -> RequestMatching.Candidate? in
            guard let id = row["entry_id"]?.string, let title = row["title"]?.string,
                let artist = row["artist"]?.string
            else { return nil }
            return RequestMatching.Candidate(id: id, title: title, artist: artist)
        }
        try bindRequests(RequestMatching.uniquePairs(rows: rows, requests: requests), observed: observed)
    }

    func unmatchedRequests() throws -> [UnmatchedRequest] {
        try unboundRequestRows().compactMap { row in
            guard let id = row["entry_id"]?.string, let title = row["title"]?.string,
                let artist = row["artist"]?.string
            else { return nil }
            let candidates = nativeRows.enumerated().compactMap { index, native -> UnmatchedRequest.Candidate? in
                guard bindings[native.token] == nil, native.title == title, native.artist == artist else { return nil }
                return UnmatchedRequest.Candidate(token: native.token, position: index + 1)
            }
            return UnmatchedRequest(
                id: id, title: title, artist: artist,
                requesterName: try store.remoteName(row["requested_by"]?.string), candidates: candidates)
        }
    }

    /// Binds a Music row the person chose to a saved request with the same song, then pairs any rows that are now unique.
    func bindRow(_ token: String, toRequest entryId: String) throws {
        guard !busy else {
            throw CadenzaError.failure("busy", "Wait for Music's current action before matching a request.")
        }
        guard let row = nativeRows.first(where: { $0.token == token }), bindings[token] == nil,
            !bindings.values.contains(entryId), let entry = try store.entry(entryId),
            entry["state"]?.string == "pending", entry["title"]?.string == row.title,
            entry["artist"]?.string == row.artist
        else {
            throw CadenzaError.failure("invalid_state", "That Music row no longer matches this saved request.")
        }
        try bindRequests([token: entryId], observed: nativeRows)
        try adoptUniqueMatches(observed: nativeRows)
        publish()
    }

    func removeUnmatchedRequest(_ entryId: String) throws {
        guard !busy else {
            throw CadenzaError.failure("busy", "Wait for Music's current action before removing a request.")
        }
        guard !bindings.values.contains(entryId) else {
            throw CadenzaError.failure("invalid_state", "This request is matched to a Music row.")
        }
        try store.remove(entryId)
        try store.bump()
        try journal.reconcileQueue(assignments: Set(bindings.values))
        publish()
    }

    private func unboundRequestRows() throws -> [SQLRow] {
        let bound = Set(bindings.values)
        return try store.pending().filter { row in
            guard let id = row["entry_id"]?.string else { return false }
            return !bound.contains(id)
        }
    }
}
