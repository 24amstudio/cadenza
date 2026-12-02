import CryptoKit
import Foundation

struct PairingHandshake {
    let hostPublicKey: Data
    let code: String
    private let sessionKey: SymmetricKey
    private let discoveryKey: SymmetricKey
    private let transcript: Data

    init(remotePublicKey: Data) throws {
        let exchange = PairingKeyExchange()
        let transcript = remotePublicKey + exchange.publicKey
        let result = try exchange.derive(peerPublicKey: remotePublicKey, transcript: transcript)
        hostPublicKey = exchange.publicKey
        code = result.code
        sessionKey = result.sessionKey
        discoveryKey = result.discoveryKey
        self.transcript = transcript
    }

    var discoveryKeyData: Data {
        discoveryKey.withUnsafeBytes { Data($0) }
    }

    func verifyRemoteConfirmation(_ mac: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: transcript + Data("remote".utf8), using: sessionKey)
    }

    func sealToken(_ token: Data) throws -> Data {
        try ChaChaPoly.seal(token, using: sessionKey).combined
    }
}
