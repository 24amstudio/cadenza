import AppKit
import SwiftUI

struct EmbeddedMusicLifecycleObserver: NSViewRepresentable {
    let controller: EmbeddedMusicWorkspaceController

    func makeNSView(context: Context) -> EmbeddedMusicLifecycleView {
        EmbeddedMusicLifecycleView(controller: controller)
    }

    func updateNSView(_ view: EmbeddedMusicLifecycleView, context: Context) {
        view.controller = controller
        controller.bind(window: view.window)
    }
}

final class EmbeddedMusicLifecycleView: NSView {
    weak var controller: EmbeddedMusicWorkspaceController?

    init(controller: EmbeddedMusicWorkspaceController) {
        self.controller = controller
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.bind(window: window)
    }
}
