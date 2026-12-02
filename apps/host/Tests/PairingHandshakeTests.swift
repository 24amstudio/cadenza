import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

struct PairingHandshakeTests {
    private func remoteSide(hostPublicKey: Data, remotePublicKey: Data, exchange: PairingKeyExchange) throws
        -> PairingKeyExchange.Result
    {
        try exchange.derive(peerPublicKey: hostPublicKey, transcript: remotePublicKey + hostPublicKey)
    }

    @Test func aRemoteThatDerivedTheSameSessionIsAcceptedAndReceivesTheToken() throws {
        let remoteExchange = PairingKeyExchange()
        let handshake = try PairingHandshake(remotePublicKey: remoteExchange.publicKey)
        let remote = try remoteSide(
            hostPublicKey: handshake.hostPublicKey, remotePublicKey: remoteExchange.publicKey, exchange: remoteExchange)
        let transcript = remoteExchange.publicKey + handshake.hostPublicKey
        let confirmation = Data(
            HMAC<SHA256>.authenticationCode(for: transcript + Data("remote".utf8), using: remote.sessionKey))

        #expect(handshake.verifyRemoteConfirmation(confirmation))

        let sealed = try handshake.sealToken(Data("device-token".utf8))
        let opened = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: remote.sessionKey)
        #expect(opened == Data("device-token".utf8))
    }

    @Test func aConfirmationFromAnInterposedKeyIsRefused() throws {
        let remoteExchange = PairingKeyExchange()
        let handshake = try PairingHandshake(remotePublicKey: remoteExchange.publicKey)
        let interloper = PairingKeyExchange()
        let interposed = try remoteSide(
            hostPublicKey: handshake.hostPublicKey, remotePublicKey: interloper.publicKey, exchange: interloper)
        let transcript = interloper.publicKey + handshake.hostPublicKey
        let confirmation = Data(
            HMAC<SHA256>.authenticationCode(for: transcript + Data("remote".utf8), using: interposed.sessionKey))

        #expect(!handshake.verifyRemoteConfirmation(confirmation))
    }

    @Test func aConfirmationForAnotherRoleIsRefused() throws {
        let remoteExchange = PairingKeyExchange()
        let handshake = try PairingHandshake(remotePublicKey: remoteExchange.publicKey)
        let remote = try remoteSide(
            hostPublicKey: handshake.hostPublicKey, remotePublicKey: remoteExchange.publicKey, exchange: remoteExchange)
        let transcript = remoteExchange.publicKey + handshake.hostPublicKey
        let hostRoleConfirmation = Data(
            HMAC<SHA256>.authenticationCode(for: transcript + Data("host".utf8), using: remote.sessionKey))

        #expect(!handshake.verifyRemoteConfirmation(hostRoleConfirmation))
    }
}
