import AppKit
import Foundation
import WebKit

@MainActor
final class SingPageWindow: NSObject, NSWindowDelegate {
    let accessToken = SingPageWindow.makeAccessToken()
    private var window: NSWindow?
    private var webView: WKWebView?
    private var requestedURL: URL?

    /// Theatre mode is a full-screen window. It exists only while it is open, so each opening starts from a clean window.
    func show(url: URL) {
        let window = window ?? makeWindow()
        if requestedURL != url {
            requestedURL = url
            webView?.load(URLRequest(url: url))
        }
        window.makeKeyAndOrderFront(nil)
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }

    func hide() {
        window?.close()
    }

    /// Leaving full screen ends Theatre mode. The window closes instead of going back into full screen.
    func windowDidExitFullScreen(_ notification: Notification) {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.window = nil
            self?.webView = nil
            self?.requestedURL = nil
        }
    }

    private func makeWindow() -> NSWindow {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.underPageBackgroundColor = .black
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = "Cadenza Theatre"
        window.backgroundColor = .black
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.delegate = self
        window.center()
        self.window = window
        self.webView = webView
        return window
    }

    private static func makeAccessToken() -> String {
        (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }
}
