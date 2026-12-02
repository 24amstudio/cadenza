import Foundation
import Testing

@testable import CadenzaHost

struct PairingFrameTests {
    private func frame(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private let keyExchange = Data(repeating: 7, count: 32).base64EncodedString()

    @Test func aKeyExchangePairingWithItsInvitationSecretDecodes() throws {
        let data = try frame([
            "version": 1,
            "type": "pair",
            "pair": ["name": "Pixel", "secret": String(repeating: "s", count: 40), "key_exchange": keyExchange],
        ])
        let decoded = try ProtocolValidation.decode(data)

        #expect(decoded.pair?.keyExchange == keyExchange)
    }

    @Test func aPairConfirmationDecodesWithItsMac() throws {
        let data = try frame([
            "version": 1,
            "type": "pair.confirm",
            "pair_confirm": ["confirmation": "bWFj"],
        ])

        #expect(try ProtocolValidation.decode(data).pairConfirm?.confirmation == "bWFj")
    }

    @Test func aPairConfirmationWithoutItsMacOrWithExtraFieldsIsRefused() throws {
        let missing = try frame(["version": 1, "type": "pair.confirm"])
        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(missing) }

        let extra = try frame([
            "version": 1,
            "type": "pair.confirm",
            "pair_confirm": ["confirmation": "bWFj", "extra": true],
        ])
        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(extra) }
    }
}
