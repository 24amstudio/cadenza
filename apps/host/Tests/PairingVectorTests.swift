import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

struct PairingVectorTests {
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    @Test func fixedKeysDeriveTheSameCodeSessionAndConfirmationAsTheKotlinRemote() throws {
        let remote = PairingKeyExchange(
            privateKey: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 1, count: 32)))
        let host = PairingKeyExchange(
            privateKey: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 2, count: 32)))
        let transcript = remote.publicKey + host.publicKey
        let derived = try remote.derive(peerPublicKey: host.publicKey, transcript: transcript)
        let mac = HMAC<SHA256>.authenticationCode(for: transcript + Data("remote".utf8), using: derived.sessionKey)

        #expect(hex(remote.publicKey) == "a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209")
        #expect(hex(host.publicKey) == "ce8d3ad1ccb633ec7b70c17814a5c76ecd029685050d344745ba05870e587d59")
        #expect(derived.code == "502163")
        #expect(
            derived.sessionKey.withUnsafeBytes { hex(Data($0)) }
                == "e2d40f12dff69be8a93e7ecfd7cf37383c700cea1d5b5f56c93b39703bf5a69d")
        #expect(hex(Data(mac)) == "c5cf62ea07e0348992be5df261b083f769a3c1e6b554fde9ed249b4da05ee623")
        #expect(derived.discoveryKey.withUnsafeBytes { hex(Data($0)) } == "78c40353175d7ccc560b333c55aa2a0c")
    }
}
