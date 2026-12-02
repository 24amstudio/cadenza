import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

struct PairingKeyExchangeTests {
    @Test func bothSidesDeriveTheSameSessionAndSixDigitCode() throws {
        let remote = PairingKeyExchange()
        let host = PairingKeyExchange()
        let transcript = remote.publicKey + host.publicKey

        let fromRemote = try remote.derive(peerPublicKey: host.publicKey, transcript: transcript)
        let fromHost = try host.derive(peerPublicKey: remote.publicKey, transcript: transcript)

        #expect(fromRemote.sessionKey == fromHost.sessionKey)
        #expect(fromRemote.code == fromHost.code)
        #expect(fromRemote.code.count == 6)
        #expect(fromRemote.code.allSatisfy { $0.isNumber })
    }

    @Test func anInterposedKeyProducesADifferentSession() throws {
        let remote = PairingKeyExchange()
        let host = PairingKeyExchange()
        let interloper = PairingKeyExchange()
        let transcript = remote.publicKey + host.publicKey

        let honest = try remote.derive(peerPublicKey: host.publicKey, transcript: transcript)
        let intercepted = try remote.derive(peerPublicKey: interloper.publicKey, transcript: transcript)

        #expect(honest.sessionKey != intercepted.sessionKey)
    }

    @Test func aTranscriptThatDiffersFromThePeersBreaksAgreement() throws {
        let remote = PairingKeyExchange()
        let host = PairingKeyExchange()

        let fromRemote = try remote.derive(
            peerPublicKey: host.publicKey, transcript: remote.publicKey + host.publicKey)
        let fromHost = try host.derive(
            peerPublicKey: remote.publicKey, transcript: host.publicKey + Data("tampered".utf8))

        #expect(fromRemote.sessionKey != fromHost.sessionKey)
    }

    @Test func aMalformedPeerKeyIsRefused() {
        let remote = PairingKeyExchange()

        #expect(throws: (any Error).self) {
            try remote.derive(peerPublicKey: Data([1, 2, 3]), transcript: Data())
        }
    }
}
