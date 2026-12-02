import Foundation

struct PeerSession: Codable, Equatable {
    let peerId: String
    let displayName: String
    let ed25519PublicKey: Data
    let discoveryKey: Data
    let wifiMacAddresses: [String]
    let trustRole: String
    let pairedAtMs: Int64
}
