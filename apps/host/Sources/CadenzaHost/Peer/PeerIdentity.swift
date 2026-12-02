import CryptoKit
import Foundation

struct PeerIdentity {
    static let account = "peer.ed25519"

    let privateKey: Curve25519.Signing.PrivateKey

    var publicKey: Data {
        privateKey.publicKey.rawRepresentation
    }

    var fingerprint: Data {
        RollingDiscoveryTag.fingerprint(ed25519PublicKey: publicKey)
    }

    static func load(from file: CredentialFile) throws -> PeerIdentity {
        if let stored = try file.read(account) {
            return PeerIdentity(privateKey: try Curve25519.Signing.PrivateKey(rawRepresentation: stored))
        }
        let created = Curve25519.Signing.PrivateKey()
        try file.write(account, created.rawRepresentation)
        return PeerIdentity(privateKey: created)
    }
}
