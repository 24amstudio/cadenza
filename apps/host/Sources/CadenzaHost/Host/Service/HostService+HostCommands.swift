import Foundation

extension HostService {
    func executeHostCommand(_ action: CommandAction) async throws {
        if action.kind.hasPrefix("sing.") {
            guard let occurrence = action.occurrenceId else {
                throw CadenzaError.failure("invalid_command", "Sing requires the current playback occurrence.")
            }
            guard try queue.snapshot().current?.occurrenceId == occurrence else {
                throw CadenzaError.failure("stale_occurrence", "The current song changed.")
            }
            try await applySing(action, occurrence: occurrence)
        } else {
            guard Self.settingKinds.contains(action.kind) else {
                throw CadenzaError.failure("invalid_command", "The Host cannot run that command.")
            }
            try await applySetting(action)
        }
        queue.publish()
    }

    func applySing(
        _ action: CommandAction, occurrence: String, beforeEffect: () throws -> Void = {}
    ) async throws {
        guard sing.capabilityAvailable else {
            throw CadenzaError.failure("sing_unavailable", "Sing is unavailable on this Host configuration.")
        }
        if action.kind == "sing.enable" { try sing.requireModelForSelectedBackend() }
        if action.kind == "sing.enable",
            sing.currentOccurrence != occurrence || sing.session.status == "failed"
                || sing.session.status == "unavailable"
        {
            await sing.prepare(for: occurrence)
        }
        guard ["sing.enable", "sing.disable", "sing.mix"].contains(action.kind) else {
            throw CadenzaError.failure("invalid_command", "Unknown Sing action.")
        }
        try beforeEffect()
        switch action.kind {
        case "sing.enable":
            try await sing.enable(for: occurrence)
            publishedState.setVideoOutputTarget(.hostDisplay)
        case "sing.disable": try sing.disable(for: occurrence)
        case "sing.mix": try sing.setVocalPercent(action.vocalPercent ?? -1, for: occurrence)
        default: break
        }
    }
}
