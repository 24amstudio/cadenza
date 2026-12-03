import AppKit
import Foundation
import Testing
import WebKit

@testable import CadenzaHost

@MainActor
struct EmbeddedWorkspaceLifecycleTests {
    @Test func replacingWorkspaceTokenInvalidatesThePriorAuthenticatedSession() throws {
        let access = EmbeddedWorkspaceAccess()
        let previous = try access.issue()
        #expect(access.authenticate(previous.token, peerId: "previous-peer"))

        let replacement = try access.issue()

        #expect(replacement.previousPeerId == "previous-peer")
        #expect(!access.accepts(previous.token))
        #expect(!access.isActive(peerId: "previous-peer"))
        #expect(access.authenticate(replacement.token, peerId: "replacement-peer"))
        #expect(!access.authenticate(replacement.token, peerId: "other-peer"))
        #expect(access.isActive(peerId: "replacement-peer"))
    }

    @Test func terminationFromAnUnownedWebViewDoesNotResetWorkspaceStatus() {
        _ = NSApplication.shared
        let controller = EmbeddedMusicWorkspaceController()
        let model = HostModel()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false)
        controller.update(model: model, isSelected: true)
        controller.bind(window: window)
        controller.navigationFinished()

        controller.webContentTerminated(WKWebView(frame: .zero))

        #expect(controller.webView == nil)
        #expect(!controller.isLoading)
        #expect(controller.statusTitle == "Music workspace ready")
        #expect(controller.statusMessage.isEmpty)
        controller.viewDisappeared()
    }
}
