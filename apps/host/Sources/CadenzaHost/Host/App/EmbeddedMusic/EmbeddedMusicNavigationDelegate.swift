import Foundation
import WebKit

@MainActor
final class EmbeddedMusicNavigationDelegate: NSObject, WKNavigationDelegate {
    private weak var controller: EmbeddedMusicWorkspaceController?
    private let port: Int

    init(controller: EmbeddedMusicWorkspaceController, port: Int) {
        self.controller = controller
        self.port = port
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        controller?.navigationStarted()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        controller?.navigationFinished()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        controller?.navigationFailed(error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        controller?.navigationFailed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        controller?.webContentTerminated(webView)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @MainActor @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url,
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme == "http", components.host == "127.0.0.1", components.port == port,
            components.user == nil, components.password == nil,
            components.path == "/" || components.path == "/index.html",
            navigationAction.targetFrame?.isMainFrame == true
        else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}
