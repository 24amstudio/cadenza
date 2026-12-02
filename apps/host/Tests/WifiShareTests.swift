import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

private final class FakeWifi: WifiInterface, @unchecked Sendable {
    private let lock = NSLock()
    private var current: String?
    private let lease: Bool
    private(set) var associations: [String] = []
    private(set) var passphrases: [String?] = []

    init(current: String?, lease: Bool) {
        self.current = current
        self.lease = lease
    }

    func currentNetworkName() -> String? { lock.withLock { current } }

    func hasIPv4Lease() -> Bool { lock.withLock { lease } }

    func associate(ssid: String, passphrase: String?) throws {
        lock.withLock {
            associations.append(ssid)
            passphrases.append(passphrase)
            current = ssid
        }
    }
}

struct WifiShareTests {
    private let discoveryKey = Data(repeating: 7, count: 16)

    private func sealedFrame(
        passphrase: String, securityType: String = "WPA2", ssid: String = "Hotel_5G",
        bssid: String = "12:34:56:78:9a:bc"
    ) throws -> WifiShareFrame {
        let key = WifiShareKey.derive(discoveryKey: discoveryKey)
        let sealed = try ChaChaPoly.seal(Data(passphrase.utf8), using: key).combined
        return WifiShareFrame(
            ssid: ssid, bssid: bssid, securityType: securityType,
            sealedPassphrase: sealed.base64EncodedString(), isHotspot: false)
    }

    @Test func shareKeyMatchesTheIndependentHkdfVectorUsedByTheRemote() {
        let key = WifiShareKey.derive(discoveryKey: discoveryKey)
        let hex = key.withUnsafeBytes { bytes in bytes.map { String(format: "%02x", $0) }.joined() }
        #expect(hex == "a9a55fceef2c37326df9c1aec279c6c89649c7d47565162b17b9292149e96d17")
    }

    @Test func aPassphraseSealedWithTheSharedKeyOpensOnTheHost() throws {
        let frame = try sealedFrame(passphrase: "correct horse")
        let credential = try WifiCredential.open(frame, shareKey: WifiShareKey.derive(discoveryKey: discoveryKey))
        #expect(credential.ssid == "Hotel_5G")
        #expect(credential.passphrase == "correct horse")
    }

    @Test func aPassphraseSealedWithAnotherPairingsKeyIsRefused() throws {
        let frame = try sealedFrame(passphrase: "correct horse")
        let other = WifiShareKey.derive(discoveryKey: Data(repeating: 9, count: 16))
        #expect(throws: (any Error).self) { try WifiCredential.open(frame, shareKey: other) }
    }

    @Test func aWpaPassphraseOutsideEightToSixtyThreeBytesIsRefused() throws {
        let key = WifiShareKey.derive(discoveryKey: discoveryKey)
        #expect(throws: (any Error).self) {
            try WifiCredential.open(try sealedFrame(passphrase: "short"), shareKey: key)
        }
        #expect(throws: (any Error).self) {
            try WifiCredential.open(try sealedFrame(passphrase: String(repeating: "x", count: 64)), shareKey: key)
        }
    }

    @Test func anOpenNetworkMustCarryNoPassphraseAndABssidMustBeWellFormed() throws {
        let key = WifiShareKey.derive(discoveryKey: discoveryKey)
        #expect(throws: (any Error).self) {
            try WifiCredential.open(try sealedFrame(passphrase: "leaked", securityType: "OPEN"), shareKey: key)
        }
        #expect(throws: (any Error).self) {
            try WifiCredential.open(try sealedFrame(passphrase: "", securityType: "OPEN", bssid: "bad"), shareKey: key)
        }
    }

    @Test func theWatchdogRollsBackOnlyAfterTheTwelveSecondLeaseDeadline() {
        let watchdog = WifiJoinWatchdog()
        #expect(watchdog.decide(elapsed: .seconds(11), joinedWithLease: false) == .waiting)
        #expect(watchdog.decide(elapsed: .seconds(12), joinedWithLease: false) == .rollBack)
        #expect(watchdog.decide(elapsed: .seconds(30), joinedWithLease: true) == .joined)
    }

    @Test func aJoinThatGetsALeaseKeepsTheSharedNetwork() async throws {
        let wifi = FakeWifi(current: "Office", lease: true)
        let credential = WifiCredential(
            ssid: "Hotel_5G", bssid: "12:34:56:78:9a:bc", securityType: "WPA2", passphrase: "correct horse",
            isHotspot: false)
        let outcome = try await WifiJoinController(wifi: wifi, pollInterval: .milliseconds(5)).join(credential)
        #expect(outcome == .joined)
        #expect(wifi.associations == ["Hotel_5G"])
    }

    @Test func aJoinWithoutALeaseReturnsToThePreviousNetworkWithoutAPassphrase() async throws {
        let wifi = FakeWifi(current: "Office", lease: false)
        let credential = WifiCredential(
            ssid: "Hotel_5G", bssid: "12:34:56:78:9a:bc", securityType: "WPA2", passphrase: "correct horse",
            isHotspot: false)
        let controller = WifiJoinController(
            wifi: wifi, watchdog: WifiJoinWatchdog(leaseDeadline: .milliseconds(60)),
            pollInterval: .milliseconds(10))
        let outcome = try await controller.join(credential)
        #expect(outcome == .rolledBack(previous: "Office"))
        #expect(wifi.associations == ["Hotel_5G", "Office"])
        #expect(wifi.passphrases == ["correct horse", nil])
    }
}
