import CryptoKit
import Foundation

struct WifiShareFrame: Codable, Sendable, Equatable {
    let ssid: String
    let bssid: String
    let securityType: String
    let sealedPassphrase: String
    let isHotspot: Bool
}

struct WifiCredential: Equatable, Sendable {
    static let securityTypes: Set<String> = ["WPA2", "WPA3", "OPEN"]

    let ssid: String
    let bssid: String
    let securityType: String
    let passphrase: String
    let isHotspot: Bool

    static func open(_ frame: WifiShareFrame, shareKey: SymmetricKey) throws -> WifiCredential {
        let refused = CadenzaError.failure("invalid_command", "The Wi-Fi details are invalid.")
        guard (1...32).contains(frame.ssid.utf8.count), isBssid(frame.bssid),
            securityTypes.contains(frame.securityType),
            let sealed = Data(base64Encoded: frame.sealedPassphrase)
        else { throw refused }
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let passphrase = String(decoding: try ChaChaPoly.open(box, using: shareKey), as: UTF8.self)
        let passphraseLength = passphrase.utf8.count
        let valid = frame.securityType == "OPEN" ? passphrase.isEmpty : (8...63).contains(passphraseLength)
        guard valid else { throw refused }
        return WifiCredential(
            ssid: frame.ssid, bssid: frame.bssid, securityType: frame.securityType,
            passphrase: passphrase, isHotspot: frame.isHotspot)
    }

    private static func isBssid(_ value: String) -> Bool {
        value.range(of: "^([0-9a-f]{2}:){5}[0-9a-f]{2}$", options: .regularExpression) != nil
    }
}

enum WifiShareKey {
    static func derive(discoveryKey: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: discoveryKey), salt: Data(),
            info: Data("cadenza wifi share v1".utf8), outputByteCount: 32)
    }
}
