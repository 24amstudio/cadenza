import Foundation
import WebKit

@MainActor
final class EmbeddedMusicTheatreBridge: NSObject, WKScriptMessageHandler {
    static let messageName = "cadenzaHost"
    static let openTheatreAction = "theatre.open"

    private weak var controller: EmbeddedMusicWorkspaceController?

    init(controller: EmbeddedMusicWorkspaceController) {
        self.controller = controller
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
            message.name == Self.messageName,
            let body = message.body as? [String: Any],
            body["action"] as? String == Self.openTheatreAction
        else { return }
        controller?.openTheatre()
    }
}
