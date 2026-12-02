import CryptoKit
import Foundation

struct PairingKeyExchange {
    struct Result {
        let sessionKey: SymmetricKey
        let discoveryKey: SymmetricKey
        let code: String
    }

    private let privateKey: Curve25519.KeyAgreement.PrivateKey

    init() {
        privateKey = Curve25519.KeyAgreement.PrivateKey()
    }

    init(privateKey: Curve25519.KeyAgreement.PrivateKey) {
        self.privateKey = privateKey
    }

    var publicKey: Data {
        privateKey.publicKey.rawRepresentation
    }

    func derive(peerPublicKey: Data, transcript: Data) throws -> Result {
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerPublicKey)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let salt = Data(SHA256.hash(data: transcript))
        let sessionKey = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt, sharedInfo: Data("cadenza-pair-v2 session".utf8), outputByteCount: 32)
        let discoveryKey = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt, sharedInfo: Data("cadenza-pair-v2 discovery".utf8), outputByteCount: 16)
        let codeBytes = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt, sharedInfo: Data("cadenza-pair-v2 code".utf8), outputByteCount: 4)
        let value = codeBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        return Result(
            sessionKey: sessionKey, discoveryKey: discoveryKey, code: String(format: "%06d", value % 1_000_000))
    }
}
