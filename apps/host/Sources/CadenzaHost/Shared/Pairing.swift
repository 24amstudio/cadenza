import Foundation

struct DeviceAuth: Codable, Sendable {
    var remoteId: String
    var token: String
    var lastCreditSequence: Int64
    var name: String? = nil
    var heartbeat: Bool? = nil
    var remoteVersion: String? = nil
    var remoteBuild: Int64? = nil
    var tasteDigest: RemoteTasteDigest? = nil
}

struct PairRequest: Codable, Sendable {
    var secret: String? = nil
    var pin: String? = nil
    var name: String
    var heartbeat: Bool? = nil
    var remoteVersion: String? = nil
    var keyExchange: String? = nil
}

struct PairChallenge: Codable, Sendable {
    var hostPublicKey: String
}

struct PairConfirmation: Codable, Sendable {
    var confirmation: String
}

struct AuthenticationStart: Codable, Sendable {
    var remoteId: String
}

struct AuthenticationChallenge: Codable, Sendable {
    var nonce: String
}

struct AuthenticationProof: Codable, Sendable {
    var remoteId: String
    var lastCreditSequence: Int64
    var proof: String
}

struct PendingAuthentication {
    let remoteId: String
    let requestId: String
    let nonce: Data
    let deadline: Int64
}

struct PendingPairing {
    let handshake: PairingHandshake
    let name: String
}

struct PairingInvitation: Codable, Sendable {
    var version: Int = 1
    var host: String
    var port: Int
    var secret: String
    var hostName: String
    var pin: String = ""
    // Present only while Cadenza Web is on. The QR code then also carries this HTTP port for the browser Remote.
    var webPort: Int? = nil
}
