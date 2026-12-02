import CryptoKit
import Foundation

enum PairingAuthentication {
    static let nonceByteCount = 32
    static let challengeLifetimeMs: Int64 = 10_000

    static func challenge() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func proof(token: String, remoteId: String, nonce: Data, lastCreditSequence: Int64) -> Data {
        let key = SymmetricKey(data: Data(token.utf8))
        return Data(
            HMAC<SHA256>.authenticationCode(
                for: message(remoteId: remoteId, nonce: nonce, lastCreditSequence: lastCreditSequence), using: key))
    }

    static func verify(
        _ proof: Data,
        token: String,
        remoteId: String,
        nonce: Data,
        lastCreditSequence: Int64
    ) -> Bool {
        guard nonce.count == nonceByteCount, proof.count == 32, lastCreditSequence >= 0 else { return false }
        let key = SymmetricKey(data: Data(token.utf8))
        return HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: message(remoteId: remoteId, nonce: nonce, lastCreditSequence: lastCreditSequence),
            using: key
        )
    }

    private static func message(remoteId: String, nonce: Data, lastCreditSequence: Int64) -> Data {
        var sequence = UInt64(lastCreditSequence).bigEndian
        return Data("cadenza-auth-proof-v1\0".utf8) + nonce + Data([0]) + Data(remoteId.utf8) + Data([0])
            + withUnsafeBytes(of: &sequence) { Data($0) }
    }
}
