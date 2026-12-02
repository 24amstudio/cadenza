import CryptoKit
import Foundation

struct HostReachability: Codable, Equatable {
    let ipv4: String?
    let ipv6LinkLocal: String?
    let wsPort: Int
    let ssidSha256: String?
    let hostVersion: String
    let isAsleep: Bool

    func seal(sessionKey: SymmetricKey) throws -> Data {
        let plaintext = try JSONEncoder().encode(self)
        return try ChaChaPoly.seal(plaintext, using: sessionKey).combined
    }

    static func open(_ sealed: Data, sessionKey: SymmetricKey) throws -> HostReachability {
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let plaintext = try ChaChaPoly.open(box, using: sessionKey)
        return try JSONDecoder().decode(HostReachability.self, from: plaintext)
    }
}
