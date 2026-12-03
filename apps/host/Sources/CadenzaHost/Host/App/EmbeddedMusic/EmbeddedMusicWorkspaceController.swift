import AppKit
import Foundation
import Observation
import WebKit

@Observable
@MainActor
final class EmbeddedMusicWorkspaceController {
    private static let maxAutomaticRecoveries = 3

    private(set) var webView: WKWebView?
    private(set) var statusTitle = "Music workspace is starting"
    private(set) var statusMessage = "Cadenza Host is preparing its local Music workspace."
    private(set) var isLoading = true
    @ObservationIgnored private weak var model: HostModel?
    @ObservationIgnored private weak var boundWindow: NSWindow?
    @ObservationIgnored private var serviceIdentity: ObjectIdentifier?
    @ObservationIgnored private var sessionToken: String?
    @ObservationIgnored private var navigationDelegate: EmbeddedMusicNavigationDelegate?
    @ObservationIgnored private var selected = false
    @ObservationIgnored private var workspaceMounted = false
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var applicationVisible = !NSApp.isHidden
    @ObservationIgnored private var selectionGrace: Task<Void, Never>?
    @ObservationIgnored private var automaticRecoveries = 0
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var applicationObservers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        applicationObservers = [
            center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.applicationDidHide() }
            },
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in self?.applicationDidUnhide() }
            },
        ]
    }

    func update(model: HostModel, isSelected: Bool) {
        self.model = model
        workspaceMounted = true
        let nextServiceIdentity = model.service.map(ObjectIdentifier.init)
        if nextServiceIdentity != serviceIdentity {
            tearDown()
            serviceIdentity = nextServiceIdentity
        }
        selectionGrace?.cancel()
        selectionGrace = nil
        selected = isSelected
        if isSelected {
            ensureWebView()
        } else {
            selectionGrace = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, !self.selected else { return }
                self.tearDown()
            }
        }
    }

    func bind(window: NSWindow?) {
        guard boundWindow !== window else { return }
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
        boundWindow = window
        windowVisible = window != nil && window?.isMiniaturized == false
        guard let window else {
            tearDown()
            return
        }
        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.windowDidMiniaturize() }
            },
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.windowDidDeminiaturize() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.windowWillClose() }
            },
        ]
        ensureWebView()
    }

    func viewDisappeared() {
        workspaceMounted = false
        selected = false
        selectionGrace?.cancel()
        selectionGrace = nil
        automaticRecoveries = 0
        tearDown()
    }

    func openTheatre() {
        model?.service?.openTheatre()
    }

    func retry() {
        automaticRecoveries = 0
        tearDown()
        ensureWebView()
    }

    func navigationStarted() {
        isLoading = true
        statusTitle = "Loading Music workspace"
        statusMessage = "Connecting to Cadenza Host on this Mac."
    }

    func navigationFinished() {
        isLoading = false
        statusTitle = "Music workspace ready"
        statusMessage = ""
    }

    func navigationFailed(_ error: Error) {
        isLoading = false
        statusTitle = "Music workspace unavailable"
        statusMessage = error.localizedDescription
    }

    func webContentTerminated(_ source: WKWebView) {
        guard webView === source else { return }
        tearDown()
        guard automaticRecoveries < Self.maxAutomaticRecoveries else {
            isLoading = false
            statusTitle = "Music workspace stopped"
            statusMessage = "The Music workspace stopped repeatedly. Retry to open it again."
            return
        }
        automaticRecoveries += 1
        ensureWebView()
    }

    private func ensureWebView() {
        guard webView == nil, workspaceMounted, selected, windowVisible, applicationVisible else { return }
        guard let model, model.running, let service = model.service else {
            statusTitle = model?.starting == true ? "Starting Cadenza Host" : "Cadenza Host is stopped"
            statusMessage =
                model?.starting == true
                ? "The local Music workspace will open when Host is ready."
                : "Start Cadenza Host to open Music, synced lyrics, search, and the queue."
            isLoading = false
            return
        }
        guard model.configuration.webEnabled else {
            statusTitle = "Cadenza Web is turned off"
            statusMessage = "Enable Cadenza Web in Network settings to use the embedded Music workspace."
            isLoading = false
            return
        }
        guard let port = Int(exactly: model.configuration.webPort) else {
            statusTitle = "Music workspace unavailable"
            statusMessage = "Cadenza Host has an invalid local Web port."
            isLoading = false
            return
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)/?embedded=host") else {
            statusTitle = "Music workspace unavailable"
            statusMessage = "Cadenza Host has an invalid local Web address."
            isLoading = false
            return
        }
        do {
            let token = try service.issueEmbeddedWorkspaceToken()
            let session = EmbeddedMusicSession(mode: "host", token: token, version: HostBuild.version)
            let sessionJSON = try JSONEncoder().encode(session)
            let sessionText = String(decoding: sessionJSON, as: UTF8.self)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.addUserScript(
                WKUserScript(
                    source:
                        "window.__CADENZA_HOST_EMBED__ = \(sessionText); document.documentElement.classList.add('host-embedded');",
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true))
            configuration.userContentController.add(
                EmbeddedMusicTheatreBridge(controller: self), name: EmbeddedMusicTheatreBridge.messageName)
            let webView = WKWebView(frame: .zero, configuration: configuration)
            webView.underPageBackgroundColor = .clear
            webView.setValue(false, forKey: "drawsBackground")
            let delegate = EmbeddedMusicNavigationDelegate(controller: self, port: port)
            webView.navigationDelegate = delegate
            navigationDelegate = delegate
            sessionToken = token
            self.webView = webView
            statusTitle = "Loading Music workspace"
            statusMessage = "Connecting to Cadenza Host on this Mac."
            isLoading = true
            webView.load(URLRequest(url: url))
        } catch {
            statusTitle = "Music workspace unavailable"
            statusMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func tearDown() {
        let token = sessionToken
        sessionToken = nil
        if let token { model?.service?.revokeEmbeddedWorkspaceToken(token) }
        guard let webView else { return }
        self.webView = nil
        webView.evaluateJavaScript(
            "document.querySelectorAll('video,audio').forEach(media => { media.pause(); media.removeAttribute('src'); media.load(); }); delete window.__CADENZA_HOST_EMBED__;"
        )
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.loadHTMLString("", baseURL: nil)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        navigationDelegate = nil
    }

    private func applicationDidHide() {
        applicationVisible = false
        tearDown()
    }

    private func applicationDidUnhide() {
        applicationVisible = true
        ensureWebView()
    }

    private func windowDidMiniaturize() {
        windowVisible = false
        tearDown()
    }

    private func windowDidDeminiaturize() {
        windowVisible = true
        ensureWebView()
    }

    private func windowWillClose() {
        windowVisible = false
        tearDown()
    }
}

private struct EmbeddedMusicSession: Encodable {
    let mode: String
    let token: String
    let version: String
}
