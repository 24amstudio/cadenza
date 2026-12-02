import Foundation
import Testing

@testable import CadenzaHost

@MainActor
struct PairingAuthenticationTests {
    private let remoteId = "00000000-0000-4000-8000-000000000001"
    private let token = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    private let nonce = Data((0..<32).map { UInt8($0) })

    @Test func authenticationProofMatchesTheRemoteVectorAndBindsTheChallenge() {
        let proof = PairingAuthentication.proof(
            token: token, remoteId: remoteId, nonce: nonce, lastCreditSequence: 42)

        #expect(
            proof.map { String(format: "%02x", $0) }.joined()
                == "f4a126310b26e9466549a9d717e6cbecf597f31be33e5611e9fd261ee2091487")
        #expect(
            PairingAuthentication.verify(
                proof, token: token, remoteId: remoteId, nonce: nonce, lastCreditSequence: 42))
        #expect(
            !PairingAuthentication.verify(
                proof, token: token, remoteId: remoteId, nonce: Data(repeating: 9, count: 32), lastCreditSequence: 42))
        #expect(
            !PairingAuthentication.verify(
                proof, token: token, remoteId: "00000000-0000-4000-8000-000000000002", nonce: nonce,
                lastCreditSequence: 42))
        #expect(
            !PairingAuthentication.verify(
                proof, token: token, remoteId: remoteId, nonce: nonce, lastCreditSequence: 43))
    }

    @Test func pairedCredentialVerificationRejectsInvalidProofAndRevokedDevices() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "cadenza-auth-" + UUID().uuidString)
        let suite = "CadenzaTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = try HostStore(directory: directory, defaults: defaults)
        let (pairedId, pairedToken) = try store.pair(name: "Pixel")
        let validProof = PairingAuthentication.proof(
            token: pairedToken, remoteId: pairedId, nonce: nonce, lastCreditSequence: 5)
        let auth = AuthenticationProof(
            remoteId: pairedId, lastCreditSequence: 5, proof: validProof.base64EncodedString())
        let invalidAuth = AuthenticationProof(
            remoteId: pairedId, lastCreditSequence: 6, proof: validProof.base64EncodedString())

        #expect(try store.authenticate(auth, nonce: nonce))
        #expect(try !store.authenticate(invalidAuth, nonce: nonce))
        try store.revoke(pairedId)
        #expect(try !store.authenticate(auth, nonce: nonce))
    }

    @Test func everyAuthenticationChallengeUsesAFreshFullLengthNonce() {
        let first = PairingAuthentication.challenge()
        let second = PairingAuthentication.challenge()

        #expect(first.count == PairingAuthentication.nonceByteCount)
        #expect(second.count == PairingAuthentication.nonceByteCount)
        #expect(first != second)
    }
}
