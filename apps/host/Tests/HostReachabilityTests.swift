import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

struct HostReachabilityTests {
    private let payload = HostReachability(
        ipv4: "192.168.1.42", ipv6LinkLocal: "fe80::1a2b:3c4d:5e6f", wsPort: 8765,
        ssidSha256: "ab12", hostVersion: "0.5.0", isAsleep: false)

    @Test func aSealedPayloadOpensOnlyWithTheSessionKey() throws {
        let key = SymmetricKey(data: Data(repeating: 5, count: 32))
        let sealed = try payload.seal(sessionKey: key)

        #expect(try HostReachability.open(sealed, sessionKey: key) == payload)
        #expect(throws: (any Error).self) {
            try HostReachability.open(sealed, sessionKey: SymmetricKey(data: Data(repeating: 6, count: 32)))
        }
    }
}
