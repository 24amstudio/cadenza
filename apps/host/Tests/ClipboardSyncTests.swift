import AppKit
import Foundation
import Testing

@testable import CadenzaHost

@MainActor
private final class ClipboardSharingState {
    var isEnabled = false
}

struct ClipboardSyncTests {
    private let remoteId = identifier()
    private let hostId = identifier()

    private func privatePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("app.cadence.test.clipboard.\(UUID().uuidString)"))
    }

    @Test func ringForgetsTheOldestDigestOnlyAfterTenNewerOnes() {
        var ring = ClipboardHashRing()
        let firstEleven = (0..<11).map { ring.insert("digest-\($0)") }
        let repeatedNewest = ring.insert("digest-10")
        let oldestKept = ring.contains("digest-0")
        let reinsertedOldest = ring.insert("digest-0")
        #expect(firstEleven.allSatisfy { $0 })
        #expect(!repeatedNewest)
        #expect(!oldestKept)
        #expect(reinsertedOldest)
    }

    @Test func payloadIsAcceptedOnlyWhenItsDigestAndBoundsHold() throws {
        let clip = ClipboardSyncPayload(
            text: "Lyrics on the Mac", clipId: identifier(), originDeviceId: remoteId, timestampMs: 1)
        #expect(try clip.validated() == clip)

        var tampered = clip
        tampered.payload = "Something else"
        #expect(throws: CadenzaError.self) { try tampered.validated() }

        let oversize = ClipboardSyncPayload(
            text: String(repeating: "a", count: ClipboardSyncPayload.maximumTextBytes + 1),
            clipId: identifier(), originDeviceId: remoteId, timestampMs: 1)
        #expect(throws: CadenzaError.self) { try oversize.validated() }

        var image = clip
        image.mimeType = "image/webp"
        #expect(throws: CadenzaError.self) { try image.validated() }
    }

    @MainActor
    @Test func localCopiesAreSentOnceAndPasswordManagerItemsAreSkipped() {
        let pasteboard = privatePasteboard()
        defer { pasteboard.releaseGlobally() }
        let monitor = HostClipboardMonitor(pasteboard: pasteboard, isSharingEnabled: { true })

        pasteboard.clearContents()
        pasteboard.setString("Copied on the Mac", forType: .string)
        #expect(monitor.localChange(originDeviceId: hostId)?.payload == "Copied on the Mac")
        #expect(monitor.localChange(originDeviceId: hostId) == nil)

        pasteboard.clearContents()
        pasteboard.setString("hunter2", forType: .string)
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        #expect(monitor.localChange(originDeviceId: hostId) == nil)
    }

    @MainActor
    @Test func remoteTextIsWrittenOnceAndNeverEchoedBack() {
        let pasteboard = privatePasteboard()
        defer { pasteboard.releaseGlobally() }
        let monitor = HostClipboardMonitor(pasteboard: pasteboard, isSharingEnabled: { true })
        let clip = ClipboardSyncPayload(
            text: "From the phone", clipId: identifier(), originDeviceId: remoteId, timestampMs: 2)

        #expect(monitor.apply(clip))
        #expect(pasteboard.string(forType: .string) == "From the phone")
        #expect(!monitor.apply(clip))
        #expect(monitor.localChange(originDeviceId: hostId) == nil)
    }

    @MainActor
    @Test func disabledSharingDoesNotReadOrApplyClipboardContent() {
        let pasteboard = privatePasteboard()
        defer { pasteboard.releaseGlobally() }
        let sharing = ClipboardSharingState()
        let monitor = HostClipboardMonitor(pasteboard: pasteboard, isSharingEnabled: { sharing.isEnabled })
        let clip = ClipboardSyncPayload(
            text: "Copied while sharing is off", clipId: identifier(), originDeviceId: remoteId, timestampMs: 2)

        pasteboard.setString(clip.payload, forType: .string)
        #expect(monitor.localChange(originDeviceId: hostId) == nil)
        #expect(!monitor.apply(clip))
        #expect(pasteboard.string(forType: .string) == clip.payload)

        sharing.isEnabled = true
        #expect(monitor.localChange(originDeviceId: hostId) == nil)
        pasteboard.clearContents()
        pasteboard.setString("Copied after sharing is on", forType: .string)
        #expect(monitor.localChange(originDeviceId: hostId)?.payload == "Copied after sharing is on")
    }

    @Test func sharingIsOnByDefaultAndFollowsTheStoredChoice() {
        let key = HostClipboardPreference.key
        defer { UserDefaults.standard.removeObject(forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        #expect(HostClipboardPreference.isEnabled)

        UserDefaults.standard.set(false, forKey: key)
        #expect(!HostClipboardPreference.isEnabled)
    }

    @Test func wireFrameKeepsTheClipAndRefusesUnknownFields() throws {
        let clip = ClipboardSyncPayload(text: "Hello", clipId: identifier(), originDeviceId: remoteId, timestampMs: 3)
        let encoded = try Wire.encode(Frame(type: "clipboard.sync", clipboard: clip))
        #expect(try ProtocolValidation.decode(encoded).clipboard == clip)

        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var fields = try #require(object["clipboard"] as? [String: Any])
        fields["extra"] = true
        object["clipboard"] = fields
        let widened = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: CadenzaError.self) { try ProtocolValidation.decode(widened) }
    }
}
