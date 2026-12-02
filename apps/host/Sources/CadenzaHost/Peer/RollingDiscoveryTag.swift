import CryptoKit
import Foundation

enum RollingDiscoveryTag {
    static let epochSeconds: Int64 = 900
    static let tagBytes = 8
    static let fingerprintBytes = 4

    static func epoch(unixSeconds: Int64) -> Int64 {
        unixSeconds / epochSeconds
    }

    static func tag(discoveryKey: SymmetricKey, epoch: Int64) -> Data {
        let message = withUnsafeBytes(of: epoch.bigEndian) { Data($0) }
        let code = HMAC<SHA256>.authenticationCode(for: message, using: discoveryKey)
        return Data(code.prefix(tagBytes))
    }

    static func matches(_ candidate: Data, discoveryKey: SymmetricKey, unixSeconds: Int64) -> Bool {
        let current = epoch(unixSeconds: unixSeconds)
        return [current, current - 1].contains { tag(discoveryKey: discoveryKey, epoch: $0) == candidate }
    }

    static func fingerprint(ed25519PublicKey: Data) -> Data {
        Data(SHA256.hash(data: ed25519PublicKey).prefix(fingerprintBytes))
    }
}
