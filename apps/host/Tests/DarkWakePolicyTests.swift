import Foundation
import Testing

@testable import CadenzaHost

struct DarkWakePolicyTests {
    @Test func aPlaybackCommandPromotesOnlyWithinTheWakeWindow() {
        #expect(!DarkWakePolicy.shouldPromote(sinceWake: nil))
        #expect(DarkWakePolicy.shouldPromote(sinceWake: .zero))
        #expect(DarkWakePolicy.shouldPromote(sinceWake: .seconds(120)))
        #expect(!DarkWakePolicy.shouldPromote(sinceWake: .seconds(121)))
        #expect(!DarkWakePolicy.shouldPromote(sinceWake: .seconds(-1)))
    }
}
