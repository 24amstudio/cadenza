import Foundation
import Network

// One browser connection. It serves a static file, or upgrades to a WebSocket that carries Remote protocol messages.
@MainActor
final class WebRemoteSession {
    // Outbound bytes waiting on the socket. Beyond this, the Host disconnects the Remote rather than buffer without limit.
    static let maximumQueuedBytes = 4_194_304

    private enum Phase {
        case head
        case socket
        case finished
    }

    private let connection: NWConnection
    /// Nil when this build bundles no Cadenza Web page. The socket still serves, and every file request gets a 404.
    private let bundle: WebRemoteBundle?
    private let allowedHosts: () -> Set<String>
    private var phase: Phase = .head
    private var buffer: [UInt8] = []
    private var queuedBytes = 0
    private var embeddedCandidate = false
    private var dispatchedFirstMessage = false
    private var embeddedAuthTimeout: Task<Void, Never>?
    var onSocketOpened: ((WebRemoteSession) -> Void)?
    var onEmbeddedWorkspaceAuthenticated: ((WebRemoteSession, String, String) -> Bool)?
    /// Called for a stage receiver's socket, with its `role` query value.
    var onStageSocketOpened: ((WebRemoteSession, String) -> Void)?
    /// Called for a Wi-Fi Remote audio socket. Its binary clock pongs reach `onBinary`.
    var onRemoteAudioSocketOpened: ((WebRemoteSession) -> Void)?
    var onSingSocketOpened: ((WebRemoteSession) -> Void)?
    var singPageToken: (@MainActor () -> String?)?
    var onBinary: (([UInt8]) -> Void)?
    private var allowsBinary = false
    var stageMediaReply: (@MainActor (WebRemoteRequest) -> WebRemoteReply?)?
    /// Answers `/api/v1/updates/` requests. Nil means updates are not served, and those requests get a 404.
    var updateReply: (@MainActor (WebRemoteRequest) -> WebRemoteReply)?
    var onText: (([UInt8]) -> Void)?
    var onSocketClosed: (() -> Void)?
    var onFinished: (() -> Void)?

    init(connection: NWConnection, bundle: WebRemoteBundle?, allowedHosts: @escaping () -> Set<String>) {
        self.connection = connection
        self.bundle = bundle
        self.allowedHosts = allowedHosts
    }

    func start(queue: DispatchQueue) {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.connectionStateChanged(state) }
        }
        connection.start(queue: queue)
    }

    /// Sends one message as a text frame, or as a binary frame for the stage's audio. `onWritten` runs once the frame
    /// has left the send queue, which is how the Remote audio stream counts frames in flight.
    func send(
        _ payload: Data, binary: Bool = false, onWritten: (@MainActor @Sendable () -> Void)? = nil
    ) -> Bool {
        guard phase == .socket else { return false }
        let bytes = [UInt8](payload)
        let frame = binary ? WebSocketFraming.binaryFrame(bytes) : WebSocketFraming.textFrame(bytes)
        guard queuedBytes + frame.count <= Self.maximumQueuedBytes else { return false }
        queuedBytes += frame.count
        let size = frame.count
        connection.send(
            content: frame, contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { [weak self] error in
                Task { @MainActor in
                    self?.frameWritten(size: size, failed: error != nil)
                    onWritten?()
                }
            })
        return true
    }

    func makeBinaryWriter() -> @Sendable (Data, @escaping @Sendable () -> Void) -> Void {
        let connection = connection
        return { payload, onWritten in
            connection.send(
                content: WebSocketFraming.binaryFrame(payload), contentContext: .defaultMessage, isComplete: true,
                completion: .contentProcessed { _ in onWritten() })
        }
    }

    // Ends the connection and notifies the owner once.
    func close() {
        finish(writing: nil)
    }

    private func connectionStateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            receive()
        case .failed, .cancelled:
            finish(writing: nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            Task { @MainActor in
                self?.received(data: data, isComplete: isComplete, failed: error != nil)
            }
        }
    }

    private func received(data: Data?, isComplete: Bool, failed: Bool) {
        guard phase != .finished else { return }
        if let data { buffer.append(contentsOf: data) }
        if failed || (isComplete && data == nil) {
            finish(writing: nil)
            return
        }
        switch phase {
        case .head:
            handleHead()
        case .socket:
            handleFrames()
        case .finished:
            return
        }
        if phase != .finished { receive() }
    }

    private func handleHead() {
        switch WebRemoteRequest.parse(buffer) {
        case .incomplete:
            return
        case .invalid:
            finish(writing: response(status: 400, contentType: nil, body: []))
        case .complete(let request, let consumed):
            buffer.removeFirst(consumed)
            route(request)
        }
    }

    private func route(_ request: WebRemoteRequest) {
        switch WebRemoteRequest.route(request, allowedHosts: allowedHosts(), singPageToken: singPageToken?()) {
        case .socket(let key):
            openSocket(key: key, embeddedCandidate: false)
        case .embeddedSocket(let key):
            openSocket(key: key, embeddedCandidate: true)
        case .stageSocket(let key, let role):
            openStageSocket(key: key, role: role)
        case .remoteAudioSocket(let key):
            openRemoteAudioSocket(key: key)
        case .singSocket(let key):
            openSingSocket(key: key)
        case .stageMedia:
            let reply = stageMediaReply?(request) ?? WebRemoteReply(status: 404)
            finish(
                writing: response(
                    status: reply.status, contentType: reply.contentType, body: reply.body,
                    extraHeaders: reply.headers))
        case .file(let path, let headOnly):
            serveFile(path: path, headOnly: headOnly)
        case .update:
            guard let updateReply else {
                finish(writing: response(status: 404, contentType: nil, body: []))
                return
            }
            let reply = updateReply(request)
            finish(
                writing: response(
                    status: reply.status, contentType: reply.contentType, body: reply.body,
                    extraHeaders: reply.headers))
        case .reject(let status):
            finish(writing: response(status: status, contentType: nil, body: []))
        }
    }

    private func serveFile(path: String, headOnly: Bool) {
        guard let bundle, let file = bundle.file(forRequestPath: path),
            let body = try? Data(contentsOf: file.url)
        else {
            finish(writing: response(status: 404, contentType: nil, body: []))
            return
        }
        let cacheControl = file.isHashedAsset ? "public, max-age=31536000, immutable" : "no-cache"
        let data = response(
            status: 200, contentType: file.contentType, body: headOnly ? [] : [UInt8](body), cacheControl: cacheControl,
            contentLength: body.count)
        finish(writing: data)
    }

    private func openSocket(key: String, embeddedCandidate: Bool) {
        phase = .socket
        self.embeddedCandidate = embeddedCandidate
        connection.send(
            content: WebSocketFraming.handshakeResponse(forKey: key), contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { _ in })
        if embeddedCandidate {
            embeddedAuthTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, !self.dispatchedFirstMessage else { return }
                self.finish(writing: WebSocketFraming.closeFrame(code: 1008))
            }
        }
        handleFrames()
    }

    private func openStageSocket(key: String, role: String) {
        phase = .socket
        connection.send(
            content: WebSocketFraming.handshakeResponse(forKey: key), contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { _ in })
        onStageSocketOpened?(self, role)
        handleFrames()
    }

    private func openSingSocket(key: String) {
        phase = .socket
        connection.send(
            content: WebSocketFraming.handshakeResponse(forKey: key), contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { _ in })
        onSingSocketOpened?(self)
        handleFrames()
    }

    private func openRemoteAudioSocket(key: String) {
        phase = .socket
        allowsBinary = true
        connection.send(
            content: WebSocketFraming.handshakeResponse(forKey: key), contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { _ in })
        onRemoteAudioSocketOpened?(self)
        handleFrames()
    }

    private func handleFrames() {
        do {
            for event in try WebSocketFraming.parseFrames(&buffer, allowsBinary: allowsBinary) {
                guard phase == .socket else { return }
                switch event {
                case .text(let bytes):
                    handleText(bytes)
                case .binary(let bytes):
                    onBinary?(bytes)
                case .ping(let payload):
                    writeControl(WebSocketFraming.pongFrame(payload))
                case .pong:
                    continue
                case .close:
                    finish(writing: WebSocketFraming.closeFrame(code: 1000))
                    return
                }
            }
        } catch let violation as WebSocketFraming.ProtocolViolation {
            finish(writing: WebSocketFraming.closeFrame(code: violation.closeCode))
        } catch {
            finish(writing: nil)
        }
    }

    private func handleText(_ bytes: [UInt8]) {
        guard !dispatchedFirstMessage else {
            onText?(bytes)
            return
        }
        guard bytes.count <= 4_096 else {
            finish(writing: WebSocketFraming.closeFrame(code: 1009))
            return
        }
        switch EmbeddedWorkspaceHandshake.parse(Data(bytes)) {
        case .embedded(let token, let clientVersion):
            guard embeddedCandidate,
                LocalAddress.isLoopback(connection.endpoint),
                onEmbeddedWorkspaceAuthenticated?(self, token, clientVersion) == true
            else {
                finish(writing: WebSocketFraming.closeFrame(code: 1008))
                return
            }
            dispatchedFirstMessage = true
            embeddedAuthTimeout?.cancel()
            embeddedAuthTimeout = nil
        case .invalid:
            finish(writing: WebSocketFraming.closeFrame(code: 1008))
        case .remote:
            dispatchedFirstMessage = true
            embeddedAuthTimeout?.cancel()
            embeddedAuthTimeout = nil
            onSocketOpened?(self)
            onText?(bytes)
        }
    }

    private func writeControl(_ frame: Data) {
        connection.send(
            content: frame, contentContext: .defaultMessage, isComplete: true,
            completion: .contentProcessed { _ in })
    }

    private func frameWritten(size: Int, failed: Bool) {
        queuedBytes -= size
        if failed { finish(writing: nil) }
    }

    // Sends an optional final write, then cancels. Callers never reuse the connection after this.
    private func finish(writing final: Data?) {
        guard phase != .finished else { return }
        let wasSocket = phase == .socket
        phase = .finished
        embeddedAuthTimeout?.cancel()
        embeddedAuthTimeout = nil
        buffer.removeAll()
        if let final {
            connection.send(
                content: final, contentContext: .defaultMessage, isComplete: true,
                completion: .contentProcessed { [weak self] _ in
                    Task { @MainActor in self?.connection.cancel() }
                })
        } else {
            connection.cancel()
        }
        if wasSocket { onSocketClosed?() }
        onFinished?()
    }

    private func response(
        status: Int, contentType: String?, body: [UInt8], cacheControl: String = "no-store", contentLength: Int? = nil,
        extraHeaders: [String] = []
    ) -> Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reason(for: status))"]
        lines.append("Content-Length: \(contentLength ?? body.count)")
        if let contentType { lines.append("Content-Type: \(contentType)") }
        lines.append(contentsOf: extraHeaders)
        lines.append("Cache-Control: \(cacheControl)")
        let contentSecurityPolicy = bundle?.contentSecurityPolicy ?? WebRemoteBundle.policy(scriptHashes: [])
        lines.append("Content-Security-Policy: \(contentSecurityPolicy)")
        lines.append("Referrer-Policy: no-referrer")
        lines.append("X-Content-Type-Options: nosniff")
        lines.append("Connection: close")
        var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(contentsOf: body)
        return data
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 416: return "Range Not Satisfiable"
        case 500: return "Internal Server Error"
        default: return "Error"
        }
    }
}
