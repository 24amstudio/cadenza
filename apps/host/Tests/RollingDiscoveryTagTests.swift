import CryptoKit
import Foundation
import Testing

@testable import CadenzaHost

struct RollingDiscoveryTagTests {
    private let discoveryKey = SymmetricKey(data: Data(repeating: 7, count: 16))

    @Test func theTagIsStableWithinAnEpochAndChangesAfterIt() {
        let first = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: 100)
        let same = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: 100)
        let next = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: 101)

        #expect(first == same)
        #expect(first != next)
        #expect(first.count == RollingDiscoveryTag.tagBytes)
    }

    @Test func aRemoteRecognisesTheCurrentAndPreviousEpochOnly() {
        let unixSeconds: Int64 = 1_796_134_800
        let epoch = RollingDiscoveryTag.epoch(unixSeconds: unixSeconds)
        let current = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: epoch)
        let previous = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: epoch - 1)
        let twoBefore = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: epoch - 2)

        #expect(RollingDiscoveryTag.matches(current, discoveryKey: discoveryKey, unixSeconds: unixSeconds))
        #expect(RollingDiscoveryTag.matches(previous, discoveryKey: discoveryKey, unixSeconds: unixSeconds))
        #expect(!RollingDiscoveryTag.matches(twoBefore, discoveryKey: discoveryKey, unixSeconds: unixSeconds))
    }

    @Test func aTagFromAnotherPairingDoesNotMatch() {
        let other = SymmetricKey(data: Data(repeating: 9, count: 16))
        let foreign = RollingDiscoveryTag.tag(discoveryKey: other, epoch: 2_000_000)

        #expect(!RollingDiscoveryTag.matches(foreign, discoveryKey: discoveryKey, unixSeconds: 2_000_000 * 900))
    }

    @Test func fixedVectorMatchesTheAndroidRemote() {
        let tag = RollingDiscoveryTag.tag(discoveryKey: discoveryKey, epoch: 1_996_134)
        #expect(tag.map { String(format: "%02x", $0) }.joined() == "5b19c46525080a86")
    }

    @Test func fingerprintIsTheFirstFourBytesOfTheSha256OfTheKey() {
        let key = Data(repeating: 3, count: 32)
        let fingerprint = RollingDiscoveryTag.fingerprint(ed25519PublicKey: key)
        #expect(fingerprint == Data(SHA256.hash(data: key).prefix(4)))
    }
}
