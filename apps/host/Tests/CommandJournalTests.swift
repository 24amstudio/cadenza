import Foundation
import Testing

@testable import CadenzaHost

@Suite(.serialized)
@MainActor
struct CommandJournalTests {
    private struct Fixture {
        let directory: URL
        let suite: String
        let defaults: UserDefaults
        let store: HostStore
        let remote: String
        let journal: CommandJournal

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeFixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "cadenza-command-journal-" + UUID().uuidString)
        let suite = "CadenzaCommandJournalTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = try HostStore(directory: directory, defaults: defaults)
        let (remote, _) = try store.pair(name: "Test Remote")
        return Fixture(
            directory: directory, suite: suite, defaults: defaults, store: store, remote: remote,
            journal: CommandJournal(store: store))
    }

    private func command(_ kind: String = "playback.pause", song: SongIdentity? = nil) -> Frame {
        var frame = Frame(type: "command", commandId: UUID().uuidString.lowercased())
        frame.action = CommandAction(kind: kind, song: song)
        return frame
    }

    private func statusRequest(for command: Frame) -> Frame {
        Frame(type: "command.status", commandId: command.commandId)
    }

    @Test func queueReviewDoesNotSettleACommandBeforeHostRestartRecovery() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let frame = command()
        try fixture.journal.prepare(frame, actor: fixture.remote, plan: nil)
        try fixture.journal.dispatched(frame, actor: fixture.remote)

        try fixture.journal.reconcileQueue(assignments: [])

        let status = try fixture.journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false)
        #expect(status.outcome == "unconfirmed")
        #expect(status.resolved == nil)
    }

    @Test func aDispatchedIntentWithoutAReceiptGetsResolvedAsUnknownAfterQueueReview() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let frame = command()
        try fixture.journal.prepare(frame, actor: fixture.remote, plan: nil)
        try fixture.journal.dispatched(frame, actor: fixture.remote)
        try fixture.journal.recoverDispatchedIntents()

        #expect(
            try fixture.journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false).outcome
                == "unconfirmed")

        try fixture.journal.reconcileQueue(assignments: [])

        let status = try fixture.journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false)
        #expect(status.outcome == "unconfirmed")
        #expect(status.resolved == true)
        #expect(try fixture.journal.previous(frame, actor: fixture.remote)?.resolved == true)
    }

    @Test func aDispatchedQueueIntentWithoutAReceiptCanBeConfirmedFromItsSavedEntry() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let entryId = UUID().uuidString.lowercased()
        let song = Song(source: "catalog", id: "123", title: "Example", artist: "Artist")
        try fixture.store.insert(song, owner: fixture.remote, id: entryId, confirmed: false)
        let frame = command("queue.enqueue", song: song.identity)
        let plan = String(
            decoding: try JSONSerialization.data(withJSONObject: ["entry_id": entryId]), as: UTF8.self)
        try fixture.journal.prepare(frame, actor: fixture.remote, plan: plan)
        try fixture.journal.dispatched(frame, actor: fixture.remote)
        try fixture.journal.recoverDispatchedIntents()

        try fixture.journal.reconcileQueue(assignments: [entryId])

        #expect(
            try fixture.journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false).outcome
                == "applied")
    }

    @Test func aDispatchedPlayNextIntentIsConfirmedFromItsSavedEntry() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let entryId = UUID().uuidString.lowercased()
        let song = Song(source: "catalog", id: "123", title: "Example", artist: "Artist")
        try fixture.store.insert(song, owner: fixture.remote, id: entryId, confirmed: false)
        let frame = command("queue.play_next", song: song.identity)
        let plan = String(
            decoding: try JSONSerialization.data(withJSONObject: ["entry_id": entryId]), as: UTF8.self)
        try fixture.journal.prepare(frame, actor: fixture.remote, plan: plan)
        try fixture.journal.dispatched(frame, actor: fixture.remote)
        try fixture.journal.recoverDispatchedIntents()

        try fixture.journal.reconcileQueue(assignments: [entryId])

        #expect(
            try fixture.journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false).outcome
                == "applied")
    }

    @Test func aPreparedIntentIsExpiredAfterHostRestart() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let frame = command()
        try fixture.journal.prepare(frame, actor: fixture.remote, plan: nil)

        let reopened = try HostStore(directory: fixture.directory, defaults: fixture.defaults)
        let journal = CommandJournal(store: reopened)
        let status = try journal.status(statusRequest(for: frame), actor: fixture.remote, queued: false)

        #expect(status.outcome == "expired")
        #expect(status.errorCode == "expired")
    }
}
