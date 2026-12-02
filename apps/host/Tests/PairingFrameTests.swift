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

    @Test func aBluetoothPinPairingMustIncludeAKeyExchange() throws {
        let data = try frame([
            "version": 1,
            "type": "pair",
            "pair": ["name": "Pixel", "pin": "1234"],
        ])

        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(data) }
    }

    @Test func aBluetoothPinPairingWithAKeyExchangeDecodes() throws {
        let data = try frame([
            "version": 1,
            "type": "pair",
            "pair": ["name": "Pixel", "pin": "1234", "key_exchange": keyExchange],
        ])

        #expect(try ProtocolValidation.decode(data).pair?.keyExchange == keyExchange)
    }

    @Test func aChallengeProofRequiresARequestAndAValidMac() throws {
        let requestId = "00000000-0000-4000-8000-000000000001"
        let start = try frame([
            "version": 1,
            "type": "auth.start",
            "request_id": requestId,
            "auth_start": ["remote_id": requestId],
        ])
        #expect(try ProtocolValidation.decode(start).authStart?.remoteId == requestId)

        let valid = try frame([
            "version": 1,
            "type": "auth.proof",
            "request_id": requestId,
            "auth_proof": [
                "remote_id": requestId,
                "last_credit_sequence": 7,
                "proof": String(repeating: "A", count: 43) + "=",
            ],
        ])
        let decoded = try ProtocolValidation.decode(valid)

        #expect(decoded.authProof?.lastCreditSequence == 7)
        #expect(decoded.authProof?.proof == String(repeating: "A", count: 43) + "=")

        let missingRequest = try frame([
            "version": 1,
            "type": "auth.proof",
            "auth_proof": ["remote_id": requestId, "last_credit_sequence": 7, "proof": "bad"],
        ])
        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(missingRequest) }

        let malformedProof = try frame([
            "version": 1,
            "type": "auth.proof",
            "request_id": requestId,
            "auth_proof": ["remote_id": requestId, "last_credit_sequence": 7, "proof": "bad"],
        ])
        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(malformedProof) }
    }
}
