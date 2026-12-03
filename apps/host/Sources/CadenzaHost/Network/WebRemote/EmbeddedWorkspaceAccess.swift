import CryptoKit
import Foundation

@MainActor
final class EmbeddedWorkspaceAccess {
    static let actorId = "61fd326a-5f4c-47a8-9b32-d79a1915b1e4"
    private static let allowedMessageTypes: Set<String> = [
        "artwork.cancel", "artwork.get", "browse.get", "clock", "command", "command.status", "lyrics.get",
        "motion.get", "artist.motion.get", "operation.cancel", "search", "search.suggest", "session.status",
        "song.prepare", "state.get", "video.play",
    ]

    private var tokenDigest: String?
    private var peerId: String?

    func issue() throws -> (token: String, previousPeerId: String?) {
        let token = try CredentialFile.randomToken()
        let previousPeerId = peerId
        tokenDigest = Self.digest(token)
        peerId = nil
        return (token, previousPeerId)
    }

    func accepts(_ token: String) -> Bool {
        guard let tokenDigest else { return false }
        return CredentialFile.equal(tokenDigest, Self.digest(token))
    }

    func authenticate(_ token: String, peerId: String) -> Bool {
        accepts(token) && claim(peerId: peerId)
    }

    func claim(peerId: String) -> Bool {
        guard tokenDigest != nil, self.peerId == nil else { return false }
        self.peerId = peerId
        return true
    }

    func isActive(peerId: String) -> Bool {
        tokenDigest != nil && self.peerId == peerId
    }

    static func allowsMessage(type: String, actionKind: String?) -> Bool {
        guard allowedMessageTypes.contains(type) else { return false }
        return type != "command" || actionKind?.hasPrefix("sing.") != true
    }

    func disconnected(peerId: String) {
        guard self.peerId == peerId else { return }
        self.peerId = nil
    }

    func revoke(matching token: String? = nil) -> String? {
        if let token, !accepts(token) { return nil }
        tokenDigest = nil
        defer { peerId = nil }
        return peerId
    }

    private static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
