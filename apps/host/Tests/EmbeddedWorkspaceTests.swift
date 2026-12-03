import Foundation
import Testing

@testable import CadenzaHost

@MainActor
struct EmbeddedWorkspaceTests {
    @Test func handshakeRequiresAnExactFirstMessageAndThirtyTwoByteToken() throws {
        let token = Data(repeating: 0, count: 32).base64EncodedString()
        let valid = try JSONSerialization.data(withJSONObject: [
            "type": "embedded.auth", "version": 1, "token": token, "client_version": "cadenza-web test",
        ])
        #expect(EmbeddedWorkspaceHandshake.parse(valid) == .embedded(token: token, clientVersion: "cadenza-web test"))

        let extraField = try JSONSerialization.data(withJSONObject: [
            "type": "embedded.auth", "version": 1, "token": token, "client_version": "cadenza-web test",
            "remote_id": "attacker",
        ])
        let shortToken = try JSONSerialization.data(withJSONObject: [
            "type": "embedded.auth", "version": 1, "token": "short", "client_version": "cadenza-web test",
        ])
        #expect(EmbeddedWorkspaceHandshake.parse(extraField) == .invalid)
        #expect(EmbeddedWorkspaceHandshake.parse(shortToken) == .invalid)
    }

    @Test func sessionTokenIsSinglePeerAndRevocationInvalidatesIt() throws {
        let access = EmbeddedWorkspaceAccess()
        let token = try access.issue().token
        #expect(access.authenticate(token, peerId: "first-peer"))
        #expect(!access.authenticate(token, peerId: "second-peer"))
        #expect(access.isActive(peerId: "first-peer"))
        #expect(access.revoke(matching: "wrong-token") == nil)
        #expect(access.isActive(peerId: "first-peer"))
        #expect(access.revoke(matching: token) == "first-peer")
        #expect(!access.accepts(token))
    }

    @Test func workspaceMessagesCannotControlSingMode() {
        #expect(EmbeddedWorkspaceAccess.allowsMessage(type: "command", actionKind: "playback.pause"))
        #expect(!EmbeddedWorkspaceAccess.allowsMessage(type: "command", actionKind: "sing.enable"))
        #expect(!EmbeddedWorkspaceAccess.allowsMessage(type: "remote.configure", actionKind: nil))
    }

    @Test func loopbackHostOriginGetsTheEmbeddedRouteOnly() {
        let local = socketRequest(host: "127.0.0.1:43129", origin: "http://127.0.0.1:43129")
        #expect(
            WebRemoteRequest.route(local, allowedHosts: ["127.0.0.1:43129"])
                == .embeddedSocket(
                    key: "dGhlIHNhbXBsZSBub25jZQ=="))

        let localhost = socketRequest(host: "localhost:43129", origin: "http://localhost:43129")
        #expect(
            WebRemoteRequest.route(localhost, allowedHosts: ["localhost:43129"])
                == .socket(
                    key: "dGhlIHNhbXBsZSBub25jZQ=="))

        let mismatch = socketRequest(host: "127.0.0.1:43129", origin: "http://localhost:43129")
        #expect(WebRemoteRequest.route(mismatch, allowedHosts: ["127.0.0.1:43129"]) == .reject(status: 403))
    }

    @Test func hostWorkspacePrincipalIsHiddenFromTheRemoteListAndCanOwnQueueRows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cadenza-embedded-\(UUID())")
        let suite = "CadenzaEmbeddedTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = try HostStore(directory: directory, defaults: defaults)
        let actor = EmbeddedWorkspaceAccess.actorId
        let song = Song(source: "catalog", id: "100", title: "Example", artist: "Example artist")

        try store.insert(song, owner: actor, id: "workspace-request", confirmed: false)

        #expect(try store.remotes().contains { $0["remote_id"]?.string == actor } == false)
        #expect(try store.entry("workspace-request")?["requested_by"]?.string == actor)
    }
}

private func socketRequest(host: String, origin: String) -> WebRemoteRequest {
    WebRemoteRequest(
        method: "GET",
        path: "/v1/socket",
        headers: [
            "host": host,
            "origin": origin,
            "upgrade": "websocket",
            "connection": "Upgrade",
            "sec-websocket-version": "13",
            "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==",
        ])
}
