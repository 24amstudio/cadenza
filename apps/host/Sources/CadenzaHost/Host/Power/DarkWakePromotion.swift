import Foundation
import IOKit.pwr_mgt

enum DarkWakePolicy {
    static let promotionWindow = Duration.seconds(120)

    static func shouldPromote(sinceWake: Duration?) -> Bool {
        guard let sinceWake else { return false }
        return sinceWake >= .zero && sinceWake <= promotionWindow
    }
}

@MainActor
final class DarkWakePromotion {
    static let shared = DarkWakePromotion()

    private var lastWake: ContinuousClock.Instant?
    private var promoted = false

    func noteWake(at instant: ContinuousClock.Instant = .now) {
        lastWake = instant
        promoted = false
    }

    func promoteForPlayback(kind: String?, now: ContinuousClock.Instant = .now) {
        guard kind?.hasPrefix("playback.") == true else { return }
        let since = lastWake.map { $0.duration(to: now) }
        guard !promoted, DarkWakePolicy.shouldPromote(sinceWake: since) else { return }
        promoted = true
        var assertion = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("Cadenza Playback" as CFString, kIOPMUserActiveLocal, &assertion)
    }
}
