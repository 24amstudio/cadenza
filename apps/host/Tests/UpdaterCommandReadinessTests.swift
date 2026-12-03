import Foundation
import Testing

@testable import CadenzaHost

@Suite(.serialized)
@MainActor
struct UpdaterCommandReadinessTests {
    @MainActor private final class FakeMusic {
        var calls: [[String]] = []
        var pauseStarted = false
        var playing = true

        func run(_ arguments: [String]) async throws -> Data {
            calls.append(arguments)
            if arguments == ["pause"] {
                pauseStarted = true
                try await Task.sleep(for: .milliseconds(250))
                playing = false
                return Data(#"{"dispatched":true,"status":\#(status())}"#.utf8)
            }
            return Data(status().utf8)
        }

        private func status() -> String {
            let state = playing ? "playing" : "paused"
            let readAt = Int64(Date().timeIntervalSince1970 * 1_000)
            return #"{"playing":\#(playing),"state":"\#(state)","volume":50,"position_ms":30000,"#
                + #""read_at_ms":\#(readAt),"shuffle":false,"repeat":"off","song":{"#
                + #""source":"unknown","id":"native-a","title":"Song","artist":"Artist","album":"Album","duration_ms":200000}}"#
        }
    }

    private struct Fixture {
        let directory: URL
        let suite: String
        let defaults: UserDefaults
        let store: HostStore
        let remote: String
        let music: FakeMusic
        let queue: QueueCoordinator

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeFixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "cadenza-updater-readiness-" + UUID().uuidString)
        let suite = "CadenzaUpdaterReadinessTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = try HostStore(directory: directory, defaults: defaults)
        let (remote, _) = try store.pair(name: "Test Remote")
        let music = FakeMusic()
        let bridge = MusicBridge()
        bridge.scriptRunner = { try await music.run($0) }
        let queue = QueueCoordinator(store: store, music: bridge, catalog: Catalog(credentials: store.credentials))
        await queue.refresh()
        return Fixture(
            directory: directory, suite: suite, defaults: defaults, store: store, remote: remote, music: music,
            queue: queue)
    }

    private func command(_ kind: String, store: HostStore) throws -> Frame {
        var frame = Frame(type: "command")
        frame.commandId = UUID().uuidString.lowercased()
        frame.hostEpoch = store.epoch
        frame.expectedRevision = try store.revision
        frame.expiresAtHostMs = monotonicMs() + 2_000
        frame.action = CommandAction(kind: kind)
        return frame
    }

    @Test func anUnconfirmedDurableReceiptDoesNotBlockInstallationReadinessOrGetReplayed() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanUp() }
        let command = try command("playback.pause", store: fixture.store)
        let journal = CommandJournal(store: fixture.store)
        try journal.prepare(command, actor: fixture.remote, plan: nil)
        try journal.dispatched(command, actor: fixture.remote)
        try journal.recoverDispatchedIntents()

        let updater = HostUpdater(directory: fixture.directory)
        try updater.validateQueueIdle(queue: fixture.queue)

        let beforeRestart = try #require(
            fixture.store.database.query(
                "SELECT phase FROM command_intents WHERE remote_id=? AND command_id=?",
                [.text(fixture.remote), .text(command.commandId ?? "")]
            ).first)
        #expect(beforeRestart["phase"]?.string == "dispatched")
        #expect(
            try journal.status(
                Frame(type: "command.status", commandId: command.commandId), actor: fixture.remote, queued: false
            ).outcome == "unconfirmed")

        let reopened = try HostStore(directory: fixture.directory, defaults: fixture.defaults)
        let reopenedJournal = CommandJournal(store: reopened)
        try reopenedJournal.recoverDispatchedIntents()
        let status = try reopenedJournal.status(
            Frame(type: "command.status", commandId: command.commandId), actor: fixture.remote, queued: false)
        #expect(status.outcome == "unconfirmed")
        #expect(status.resolved == nil)
        #expect(!fixture.music.calls.contains(["pause"]))
    }

    @Test func aMusicActionRunningNowBlocksInstallationUntilItFinishes() async throws {
        let fixture = try await makeFixture()
        defer { fixture.cleanUp() }
        let command = try command("playback.pause", store: fixture.store)
        let updater = HostUpdater(directory: fixture.directory)
        let action = Task { try await fixture.queue.execute(command, actor: fixture.remote) }

        for _ in 0..<100 where !fixture.music.pauseStarted {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(fixture.music.pauseStarted)
        #expect(throws: CadenzaError.self) { try updater.validateQueueIdle(queue: fixture.queue) }

        let result = try await action.value
        #expect(result.outcome == "applied")
        try updater.validateQueueIdle(queue: fixture.queue)
    }
}
