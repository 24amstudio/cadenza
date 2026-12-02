import AVFAudio
import Foundation

struct SingAudioFormat: Equatable, Sendable {
    let sampleRate: Double
    let channelCount: Int
}

struct SingAudioBuffer: @unchecked Sendable {
    let format: SingAudioFormat
    let frameCount: Int
    let samples: AVAudioPCMBuffer
    /// The device clock time of the first sample, in mach absolute time. Zero when the source supplies none.
    let hostTime: UInt64
    private let lease: SingAudioBufferLease?

    init(
        format: SingAudioFormat,
        frameCount: Int,
        samples: AVAudioPCMBuffer,
        lease: SingAudioBufferLease? = nil,
        hostTime: UInt64 = 0
    ) {
        self.format = format
        self.frameCount = frameCount
        self.samples = samples
        self.lease = lease
        self.hostTime = hostTime
    }

    func release() {
        lease?.release()
    }
}

final class SingAudioBufferLease: @unchecked Sendable {
    private let lock = NSLock()
    private var returned = false
    private let onRelease: () -> Void

    init(onRelease: @escaping () -> Void) {
        self.onRelease = onRelease
    }

    func release() {
        lock.lock()
        guard !returned else {
            lock.unlock()
            return
        }
        returned = true
        lock.unlock()
        onRelease()
    }
}

enum SingAudioError: LocalizedError {
    case unavailable(String)
    case modelNotInstalled
    case staleOccurrence
    case invalidMix

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .modelNotInstalled: return "Download the Sing model in Cadenza Host settings before using Sing."
        case .staleOccurrence: return "The current song changed. Prepare Sing again."
        case .invalidMix: return "Choose a vocal mix from 0 to 100 percent."
        }
    }
}

protocol SingCaptureRoute: AnyObject, Sendable {
    var format: SingAudioFormat? { get }
    var isAvailable: Bool { get }
    func start(_ receive: @escaping @Sendable (SingAudioBuffer) -> Void) async throws
    func stop()
}

protocol SingSeparator: AnyObject, Sendable {
    var backend: String { get }
    var modelRevision: String { get }
    /// How far processed audio trails the Music timeline. Remote progress and lyrics are shifted by this amount.
    var playbackDelayMs: Int64 { get }
    func prepare(format: SingAudioFormat) async throws -> Int64
    func process(_ input: SingAudioBuffer, vocalPercent: Int) throws -> SingAudioBuffer
    /// Releases the model and its working memory. A later `prepare` loads it again.
    func unload()
}

extension SingSeparator {
    var playbackDelayMs: Int64 { 0 }
    func unload() {}
}

protocol SingStreamingSeparator: SingSeparator {
    func processStreaming(_ input: SingAudioBuffer, vocalPercent: Int) throws -> [SingAudioBuffer]
    func finishStreaming() throws -> [SingAudioBuffer]
    /// Drops buffered input so audio from before a pause or seek never reaches the output.
    func discardStreamingState()
}

extension SingStreamingSeparator {
    func discardStreamingState() {}
}

protocol SingOutputSink: AnyObject, Sendable {
    var onFailure: (@Sendable (String) -> Void)? { get set }
    func start(format: SingAudioFormat) throws
    func enqueue(_ buffer: SingAudioBuffer)
    func stop()
    /// Drops audio already scheduled for playback.
    func flush()
}

extension SingOutputSink {
    func flush() {}
}

/// Safe default until a native Core Audio tap and a validated model backend are installed.
final class UnavailableSingRoute: SingCaptureRoute, @unchecked Sendable {
    var format: SingAudioFormat? { nil }
    var isAvailable: Bool { false }

    func start(_ receive: @escaping @Sendable (SingAudioBuffer) -> Void) async throws {
        throw SingAudioError.unavailable("Audio capture is not available on this Host.")
    }

    func stop() {}
}

final class UnavailableSingSeparator: SingSeparator, @unchecked Sendable {
    let backend = "none"
    let modelRevision = "none"

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        throw SingAudioError.unavailable("No Sing separation backend is installed.")
    }

    func process(_ input: SingAudioBuffer, vocalPercent: Int) throws -> SingAudioBuffer {
        throw SingAudioError.unavailable("No Sing separation backend is installed.")
    }
}

final class UnavailableSingOutput: SingOutputSink, @unchecked Sendable {
    var onFailure: (@Sendable (String) -> Void)?

    func start(format: SingAudioFormat) throws {
        throw SingAudioError.unavailable("No Sing audio output is installed.")
    }

    func enqueue(_ buffer: SingAudioBuffer) {}

    func stop() {}
}

final class SingMixState: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func set(_ value: Int) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
final class SingCoordinator {
    private let maximumStartupLatencyMs: Int64 = 1_000
    private let route: SingCaptureRoute
    private var separator: SingSeparator
    /// True when no backend was passed in, so the backend follows whether the Sing model is installed.
    private let dynamicBackend: Bool
    private let output: SingOutputSink
    /// Answers whether the verified Sing model is installed. Wired to the Sing model manager by the Host.
    var modelInstalled: () -> Bool = { false }
    /// Answers whether the thermal budget allows new separation. Wired to the energy monitor by the Host.
    var budgetAllowsInference: () -> Bool = { true }
    private let mixState = SingMixState()
    private var pipeline: SingAudioPipeline?
    private(set) var session = SingSession()
    private var occurrenceId: String?
    private var preparationGeneration = 0
    private var modelRelease: Task<Void, Never>?
    /// How long an idle separator keeps its model before releasing it. The next Sing preparation then loads it again.
    static let modelIdleReleaseSeconds = 60
    static let startingVocalPercent = 100
    private var wantsActive = false
    private(set) var followTask: Task<Void, Never>?
    var onSessionChanged: (() -> Void)?
    var onLifecycle: ((HostLogLevel, String, String, [String: String]) -> Void)?

    var currentOccurrence: String? { occurrenceId }
    var capabilityAvailable: Bool {
        guard separator.backend != "none" else { return false }
        #if !arch(arm64)
            if separator.backend == "mlx-mel-roformer" {
                return false
            }
        #endif
        return true
    }

    /// The session as published to Remotes, including whether the Sing model is installed.
    var publishedSession: SingSession {
        var value = session
        value.modelReady = modelInstalled()
        return value
    }

    init(
        route: SingCaptureRoute = CoreAudioSingRoute(),
        separator: SingSeparator? = nil,
        output: SingOutputSink = AVAudioSingOutput()
    ) {
        self.route = route
        self.separator = separator ?? SingSeparatorFactory.defaultBackend(modelInstalled: false)
        dynamicBackend = separator == nil
        self.output = output
    }

    /// Default backends follow the installed model, so a verified download takes effect without a restart.
    private func selectSeparator() {
        guard dynamicBackend else { return }
        separator = SingSeparatorFactory.defaultBackend(modelInstalled: modelInstalled())
    }

    /// Throws a clean `sing_model_not_installed` error when the selected backend needs a model that is missing.
    func requireModelForSelectedBackend() throws {
        selectSeparator()
        guard separator.backend == "mlx-mel-roformer", !modelInstalled() else { return }
        throw CadenzaError.failure(
            "sing_model_not_installed", SingAudioError.modelNotInstalled.localizedDescription)
    }

    func prepare(for occurrence: String) async {
        onLifecycle?(.info, "sing.prepare.started", "Sing preparation started", ["occurrence_id": occurrence])
        modelRelease?.cancel()
        modelRelease = nil
        stop()
        selectSeparator()
        preparationGeneration += 1
        let generation = preparationGeneration
        occurrenceId = occurrence
        session = SingSession(
            status: "preparing", vocalPercent: session.vocalPercent, backend: separator.backend,
            modelRevision: separator.modelRevision)
        mixState.set(session.vocalPercent)
        onLifecycle?(
            .info,
            "sing.backend.selected",
            "Sing backend selected",
            ["occurrence_id": occurrence, "backend": separator.backend, "model_revision": separator.modelRevision]
        )
        onSessionChanged?()
        guard route.isAvailable, let format = route.format else {
            fail("Audio capture is unavailable. Grant system audio access and choose a supported output.")
            return
        }
        do {
            let latency = try await separator.prepare(format: format)
            guard generation == preparationGeneration, occurrenceId == occurrence else { return }
            guard latency <= maximumStartupLatencyMs else {
                fail("The Sing model takes too long to prime for live playback.")
                return
            }
            session.latencyMs = latency
            session.status = "ready"
            onLifecycle?(
                .info,
                "sing.prepare.ready",
                "Sing preparation completed",
                ["occurrence_id": occurrence, "latency_ms": String(latency)]
            )
            onSessionChanged?()
        } catch {
            guard generation == preparationGeneration, occurrenceId == occurrence else { return }
            fail(error.localizedDescription)
        }
    }

    func enable(for occurrence: String) async throws {
        try checkOccurrence(occurrence)
        guard budgetAllowsInference() else {
            throw SingAudioError.unavailable("Sing is paused while this host is under heavy thermal load.")
        }
        onLifecycle?(.info, "sing.enable.started", "Sing enable started", ["occurrence_id": occurrence])
        guard session.status == "ready" else {
            throw SingAudioError.unavailable(session.issue ?? "Sing is not ready.")
        }
        guard let format = route.format else {
            throw SingAudioError.unavailable("The Music output format is unavailable.")
        }
        applyStartingVocalLevel()
        output.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.occurrenceId == occurrence else {
                    return
                }
                self.fail(message)
            }
        }
        let generation = preparationGeneration
        var startedPipeline: SingAudioPipeline?
        do {
            try output.start(format: format)
            let route = route
            let expectedOccurrence = occurrence
            let pipeline = SingAudioPipeline(
                separator: separator,
                output: output,
                mixState: mixState,
                onFailure: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.occurrenceId == expectedOccurrence else { return }
                        self.fail(message)
                    }
                })
            pipeline.start()
            startedPipeline = pipeline
            self.pipeline = pipeline
            try await route.start { buffer in
                pipeline.submit(buffer)
            }
            guard occurrenceId == occurrence, generation == preparationGeneration else {
                route.stop()
                throw SingAudioError.staleOccurrence
            }
        } catch {
            onLifecycle?(.error, "sing.enable.failed", error.localizedDescription, ["occurrence_id": occurrence])
            if let startedPipeline {
                startedPipeline.stop()
                if let activePipeline = self.pipeline, activePipeline === startedPipeline {
                    self.pipeline = nil
                    output.stop()
                    output.onFailure = nil
                }
            } else {
                output.stop()
                output.onFailure = nil
            }
            if generation == preparationGeneration {
                session.status = "failed"
                session.issue = error.localizedDescription
                onSessionChanged?()
            }
            throw error
        }
        session.status = "active"
        wantsActive = true
        onLifecycle?(.info, "sing.enable.active", "Sing is active", ["occurrence_id": occurrence])
    }

    func disable(for occurrence: String) throws {
        try checkOccurrence(occurrence)
        wantsActive = false
        stop()
        if session.status == "preparing" { session.status = "unavailable" }
    }

    func setVocalPercent(_ value: Int, for occurrence: String) throws {
        try checkOccurrence(occurrence)
        guard (0...100).contains(value) else { throw SingAudioError.invalidMix }
        guard session.status == "ready" || session.status == "active" else {
            throw SingAudioError.unavailable(session.issue ?? "Sing is not ready.")
        }
        session.vocalPercent = value
        mixState.set(value)
    }

    /// Remote progress is shifted back by this delay so lyrics follow the audio the listener hears.
    var playbackDelayMs: Int64 {
        session.status == "active" ? separator.playbackDelayMs : 0
    }

    /// Cuts audio already queued for playback, so a pause, seek or skip is heard immediately.
    func interruptPlayback() {
        pipeline?.flush()
    }

    func stop() {
        preparationGeneration += 1
        route.stop()
        pipeline?.stop()
        pipeline = nil
        output.stop()
        output.onFailure = nil
        if session.status == "active" { session.status = "ready" }
    }

    func shutDown() {
        wantsActive = false
        followTask?.cancel()
        followTask = nil
        stop()
    }

    func occurrenceChanged(to next: String?) {
        guard occurrenceId != next else { return }
        if occurrenceId != nil { invalidate() }
        guard wantsActive, let next else { return }
        occurrenceId = next
        session = SingSession(
            status: "preparing", vocalPercent: session.vocalPercent, backend: separator.backend,
            modelRevision: separator.modelRevision)
        followTask = Task { @MainActor [weak self] in await self?.follow(next) }
    }

    private func follow(_ occurrence: String) async {
        await prepare(for: occurrence)
        guard wantsActive, occurrenceId == occurrence, session.status == "ready" else { return }
        do {
            try await enable(for: occurrence)
        } catch {
            wantsActive = false
        }
    }

    private func applyStartingVocalLevel() {
        guard !wantsActive, session.vocalPercent == 0 else { return }
        session.vocalPercent = Self.startingVocalPercent
        mixState.set(session.vocalPercent)
    }

    private func invalidate() {
        followTask?.cancel()
        followTask = nil
        preparationGeneration += 1
        route.stop()
        pipeline?.stop()
        pipeline = nil
        output.stop()
        output.onFailure = nil
        occurrenceId = nil
        session = SingSession(vocalPercent: session.vocalPercent)
        scheduleModelRelease()
    }

    private func scheduleModelRelease() {
        guard modelRelease == nil else { return }
        modelRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.modelIdleReleaseSeconds))
            guard let self, !Task.isCancelled else { return }
            self.modelRelease = nil
            // A song prepared meanwhile owns the model.
            if self.occurrenceId == nil { self.separator.unload() }
        }
    }

    private func checkOccurrence(_ value: String) throws {
        guard occurrenceId == value else { throw SingAudioError.staleOccurrence }
    }

    private func fail(_ message: String) {
        onLifecycle?(.error, "sing.failed", message, ["occurrence_id": occurrenceId ?? ""])
        wantsActive = false
        route.stop()
        pipeline?.stop()
        pipeline = nil
        output.stop()
        output.onFailure = nil
        session.status = "failed"
        session.issue = message
        onSessionChanged?()
    }
}
