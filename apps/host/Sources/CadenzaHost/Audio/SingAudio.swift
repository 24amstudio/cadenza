import AVFAudio
import Foundation
import Synchronization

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
    let samplePosition: Int64?
    private let lease: SingAudioBufferLease?

    init(
        format: SingAudioFormat,
        frameCount: Int,
        samples: AVAudioPCMBuffer,
        lease: SingAudioBufferLease? = nil,
        hostTime: UInt64 = 0,
        samplePosition: Int64? = nil
    ) {
        self.format = format
        self.frameCount = frameCount
        self.samples = samples
        self.lease = lease
        self.hostTime = hostTime
        self.samplePosition = samplePosition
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
    var onFailure: (@Sendable (String) -> Void)? { get set }
    var onDrops: (@Sendable (SingCaptureDropDelta) -> Void)? { get set }
    var format: SingAudioFormat? { get }
    var isAvailable: Bool { get }
    func start(_ receive: @escaping @Sendable (SingAudioBuffer) -> Void) async throws
    func start(
        _ receive: @escaping @Sendable (SingAudioBuffer) -> Void,
        realtimeDryCapture: SingRealtimeDryCapture?
    ) async throws
    func stop()
}

extension SingCaptureRoute {
    var onFailure: (@Sendable (String) -> Void)? {
        get { nil }
        set {}
    }

    var onDrops: (@Sendable (SingCaptureDropDelta) -> Void)? {
        get { nil }
        set {}
    }

    func start(
        _ receive: @escaping @Sendable (SingAudioBuffer) -> Void,
        realtimeDryCapture: SingRealtimeDryCapture?
    ) async throws {
        try await start(receive)
    }
}

protocol SingRealtimeDryCapture: AnyObject, Sendable {
    func captureDry(
        _ buffers: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        samplePosition: Int64
    )
}

protocol SingSeparator: AnyObject, Sendable {
    var backend: String { get }
    var modelRevision: String { get }
    /// How far processed audio trails the Music timeline. Remote progress and lyrics are shifted by this amount.
    var playbackDelayMs: Int64 { get }
    func prepare(format: SingAudioFormat) async throws -> Int64
    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer
    /// Releases the model and its working memory. A later `prepare` loads it again.
    func unload()
}

extension SingSeparator {
    var playbackDelayMs: Int64 { 0 }
    func unload() {}
}

protocol SingStreamingSeparator: SingSeparator {
    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer]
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
    func start(format: SingAudioFormat, playbackDelayMs: Int64) throws
    func start(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) throws
    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64)
    func stop()
    /// Drops audio already scheduled for playback.
    func flush()
}

extension SingOutputSink {
    func start(format: SingAudioFormat, playbackDelayMs: Int64) throws {
        try start(format: format)
    }

    func start(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) throws {
        try start(format: format, playbackDelayMs: playbackDelayMs)
    }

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

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer {
        throw SingAudioError.unavailable("No Sing separation backend is installed.")
    }
}

final class UnavailableSingOutput: SingOutputSink, @unchecked Sendable {
    var onFailure: (@Sendable (String) -> Void)?

    func start(format: SingAudioFormat) throws {
        throw SingAudioError.unavailable("No Sing audio output is installed.")
    }

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {}

    func stop() {}
}

final class SingMixState: @unchecked Sendable {
    private let value = Atomic<Int32>(0)

    func set(_ value: Int) {
        self.value.store(Int32(min(100, max(0, value))), ordering: .releasing)
    }

    func get() -> Int {
        Int(value.load(ordering: .acquiring))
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
    private let inferenceTelemetry = SingInferenceTelemetry()
    /// Answers whether the verified Sing model is installed. Wired to the Sing model manager by the Host.
    var modelInstalled: () -> Bool = { false }
    /// Answers whether the thermal budget allows new separation. Wired to the energy monitor by the Host.
    var budgetAllowsInference: () -> Bool = { true }
    private let mixState = SingMixState()
    private var pipeline: SingAudioPipeline?
    private(set) var session = SingSession()
    private var occurrenceId: String?
    private var preparationGeneration = 0
    private var powerTransitionGeneration = 0
    private var powerSuspensionGeneration = 0
    private var powerSuspensionTask: Task<Void, Never>?
    private var inferenceSummaryTask: Task<Void, Never>?
    private var modelRelease: Task<Void, Never>?
    /// How long an idle separator keeps its model before releasing it. The next Sing preparation then loads it again.
    static let modelIdleReleaseSeconds = 60
    static let startingVocalPercent = 50
    private var wantsActive = false
    private var inferenceAllowed = true
    private var powerGuardSuspended = false
    private var powerGuardReason: String?
    private(set) var followTask: Task<Void, Never>?
    var onSessionChanged: (() -> Void)?
    var onLifecycle: ((HostLogLevel, String, String, [String: String]) -> Void)?

    var currentOccurrence: String? { occurrenceId }
    var runtimeStatus: SingRuntimeStatus {
        let state: SingRuntimeState
        if wantsActive, powerGuardSuspended {
            state = .pausedThermal
        } else if wantsActive, session.status == "active" {
            state = .active
        } else if session.status == "preparing" || (wantsActive && session.status == "ready") {
            state = .warming
        } else {
            state = .off
        }
        return SingRuntimeStatus(
            singState: state,
            singPauseReason: state == .pausedThermal ? powerGuardReason : nil)
    }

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
        let selected = SingSeparatorFactory.defaultBackend(modelInstalled: modelInstalled())
        guard selected.backend != separator.backend else { return }
        separator = selected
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
        preparationGeneration += 1
        let generation = preparationGeneration
        occurrenceId = occurrence
        await waitForPowerSuspension()
        guard generation == preparationGeneration, occurrenceId == occurrence else { return }
        selectSeparator()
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
            if wantsActive, !canRunInference {
                markPowerSuspended(reason: powerGuardReason ?? "operating_budget")
                onSessionChanged?()
            }
        } catch {
            guard generation == preparationGeneration, occurrenceId == occurrence else { return }
            fail(error.localizedDescription)
        }
    }

    func enable(for occurrence: String) async throws {
        try await enable(for: occurrence, resetsVocalLevel: true)
    }

    private func enable(for occurrence: String, resetsVocalLevel: Bool) async throws {
        try checkOccurrence(occurrence)
        guard canRunInference, !powerGuardSuspended else {
            throw SingAudioError.unavailable("Sing is paused by this Host's power guard.")
        }
        if session.status == "active" { return }
        let previousWantsActive = wantsActive
        if resetsVocalLevel, !previousWantsActive {
            session.vocalPercent = Self.startingVocalPercent
            mixState.set(session.vocalPercent)
        }
        let requestedGeneration = preparationGeneration
        wantsActive = true
        onSessionChanged?()
        await waitForPowerSuspension()
        guard requestedGeneration == preparationGeneration, occurrenceId == occurrence else {
            if requestedGeneration == preparationGeneration, !powerGuardSuspended {
                wantsActive = previousWantsActive
            }
            throw SingAudioError.staleOccurrence
        }
        guard canRunInference, !powerGuardSuspended else {
            if requestedGeneration == preparationGeneration, !powerGuardSuspended {
                wantsActive = previousWantsActive
            }
            throw SingAudioError.unavailable("Sing is paused by this Host's power guard.")
        }
        onLifecycle?(.info, "sing.enable.started", "Sing enable started", ["occurrence_id": occurrence])
        guard session.status == "ready" else {
            if requestedGeneration == preparationGeneration, !powerGuardSuspended {
                wantsActive = previousWantsActive
            }
            throw SingAudioError.unavailable(session.issue ?? "Sing is not ready.")
        }
        guard let format = route.format else {
            if requestedGeneration == preparationGeneration, !powerGuardSuspended {
                wantsActive = previousWantsActive
            }
            throw SingAudioError.unavailable("The Music output format is unavailable.")
        }
        let generation = preparationGeneration
        installRouteCallbacks(for: occurrence, generation: generation)
        output.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.occurrenceId == occurrence, self.preparationGeneration == generation else {
                    return
                }
                self.fail(message)
            }
        }
        var startedPipeline: SingAudioPipeline?
        do {
            try output.start(
                format: format,
                playbackDelayMs: max(separator.playbackDelayMs, session.latencyMs ?? 0),
                mixState: mixState)
            let route = route
            let expectedOccurrence = occurrence
            let pipeline = SingAudioPipeline(
                separator: separator,
                output: output,
                onFailure: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self,
                            self.occurrenceId == expectedOccurrence,
                            self.preparationGeneration == generation
                        else { return }
                        self.fail(message)
                    }
                },
                onInputDropped: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self,
                            self.occurrenceId == expectedOccurrence,
                            self.preparationGeneration == generation,
                            self.wantsActive,
                            !self.powerGuardSuspended
                        else { return }
                        self.onLifecycle?(
                            .warning,
                            "sing.input.dropped",
                            "A Sing capture buffer was dropped because the separator queue reached its bound",
                            ["reason": "separator_queue_full"])
                    }
                })
            pipeline.start()
            startInferenceTelemetry()
            startedPipeline = pipeline
            self.pipeline = pipeline
            try await route.start(
                { buffer in pipeline.submit(buffer) },
                realtimeDryCapture: output as? SingRealtimeDryCapture)
            guard occurrenceId == occurrence, generation == preparationGeneration else {
                if occurrenceId == occurrence, powerGuardSuspended {
                    return
                }
                route.stop()
                throw SingAudioError.staleOccurrence
            }
            if powerGuardSuspended || !canRunInference {
                suspendForPower(reason: powerGuardReason ?? "operating_budget")
                await waitForPowerSuspension()
                return
            }
        } catch {
            if generation != preparationGeneration, occurrenceId == occurrence, powerGuardSuspended {
                return
            }
            if generation == preparationGeneration { clearRouteCallbacks() }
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
            stopInferenceTelemetry(reason: "enable_failed")
            if generation == preparationGeneration, !powerGuardSuspended {
                wantsActive = previousWantsActive
            }
            throw error
        }
        session.status = "active"
        powerGuardSuspended = false
        onLifecycle?(.info, "sing.enable.active", "Sing is active", ["occurrence_id": occurrence])
        startInferenceSummaryTask()
        onSessionChanged?()
    }

    func disable(for occurrence: String) throws {
        try checkOccurrence(occurrence)
        powerTransitionGeneration += 1
        wantsActive = false
        powerGuardSuspended = false
        stop()
        if session.status == "preparing" { session.status = "unavailable" }
        onSessionChanged?()
    }

    func setVocalPercent(_ value: Int, for occurrence: String) throws {
        try checkOccurrence(occurrence)
        guard (0...100).contains(value) else { throw SingAudioError.invalidMix }
        guard
            session.status == "ready" || session.status == "active"
                || (session.status == "preparing" && wantsActive)
        else {
            throw SingAudioError.unavailable(session.issue ?? "Sing is not ready.")
        }
        session.vocalPercent = value
        mixState.set(value)
        if value == 100, wantsActive {
            try disable(for: occurrence)
        } else {
            onSessionChanged?()
        }
    }

    /// Remote progress is shifted back by this delay so lyrics follow the audio the listener hears.
    var playbackDelayMs: Int64 {
        guard session.status == "active", !powerGuardSuspended else { return 0 }
        let requestedDelayMs = max(0, max(separator.playbackDelayMs, session.latencyMs ?? 0))
        guard let appliedDelayMs = (output as? SingAppliedPlaybackDelay)?.appliedPlaybackDelayMs,
            appliedDelayMs.isFinite,
            appliedDelayMs >= 0
        else { return requestedDelayMs }
        return Int64(appliedDelayMs.rounded())
    }

    func setPowerGuard(reason: String?) async {
        let allowed = reason == nil && budgetAllowsInference()
        let nextReason = allowed ? nil : (reason ?? "operating_budget")
        guard allowed != inferenceAllowed || nextReason != powerGuardReason else { return }
        powerTransitionGeneration += 1
        let transitionGeneration = powerTransitionGeneration
        let previousReason = powerGuardReason
        inferenceAllowed = allowed
        if !allowed || !powerGuardSuspended { powerGuardReason = nextReason }
        if !allowed {
            if wantsActive, !powerGuardSuspended {
                suspendForPower(reason: nextReason ?? "operating_budget")
            } else if wantsActive, previousReason != nextReason {
                onSessionChanged?()
            }
            await waitForPowerSuspension()
            return
        }
        guard powerGuardSuspended else { return }
        guard wantsActive, let occurrence = occurrenceId else { return }
        onLifecycle?(
            .info, "sing.power.resume.started", "Sing resuming after the Host power guard cleared",
            ["occurrence_id": occurrence])
        await waitForPowerSuspension()
        guard transitionGeneration == powerTransitionGeneration,
            inferenceAllowed,
            canRunInference,
            powerGuardSuspended,
            wantsActive,
            occurrenceId == occurrence
        else { return }
        powerGuardSuspended = false
        powerGuardReason = nil
        await prepare(for: occurrence)
        guard transitionGeneration == powerTransitionGeneration,
            wantsActive,
            occurrenceId == occurrence,
            !powerGuardSuspended
        else { return }
        guard session.status == "ready", canRunInference else {
            if session.status == "failed", transitionGeneration == powerTransitionGeneration { wantsActive = false }
            return
        }
        do {
            try await enable(for: occurrence, resetsVocalLevel: false)
        } catch {
            if session.status == "failed", transitionGeneration == powerTransitionGeneration { wantsActive = false }
        }
    }

    /// Cuts audio already queued for playback, so a pause, seek or skip is heard immediately.
    func interruptPlayback() {
        pipeline?.flush()
    }

    func stop() {
        preparationGeneration += 1
        clearRouteCallbacks()
        route.stop()
        pipeline?.stop()
        pipeline = nil
        stopInferenceTelemetry(reason: "stopped")
        output.stop()
        output.onFailure = nil
        if session.status == "active" { session.status = "ready" }
    }

    func shutDown() {
        powerTransitionGeneration += 1
        wantsActive = false
        powerGuardSuspended = false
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
        guard canRunInference else {
            markPowerSuspended(reason: powerGuardReason ?? "operating_budget")
            onSessionChanged?()
            return
        }
        await prepare(for: occurrence)
        guard wantsActive, occurrenceId == occurrence, session.status == "ready" else { return }
        do {
            try await enable(for: occurrence, resetsVocalLevel: false)
        } catch {
            if !powerGuardSuspended { wantsActive = false }
        }
    }

    private func invalidate() {
        followTask?.cancel()
        followTask = nil
        powerTransitionGeneration += 1
        preparationGeneration += 1
        clearRouteCallbacks()
        route.stop()
        pipeline?.stop()
        pipeline = nil
        stopInferenceTelemetry(reason: "occurrence_changed")
        output.stop()
        output.onFailure = nil
        powerGuardSuspended = false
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
        powerTransitionGeneration += 1
        preparationGeneration += 1
        onLifecycle?(.error, "sing.failed", message, ["occurrence_id": occurrenceId ?? ""])
        wantsActive = false
        clearRouteCallbacks()
        route.stop()
        pipeline?.stop()
        pipeline = nil
        stopInferenceTelemetry(reason: "failed")
        output.stop()
        output.onFailure = nil
        powerGuardSuspended = false
        session.status = "failed"
        session.issue = message
        onSessionChanged?()
    }

    private var canRunInference: Bool {
        inferenceAllowed && budgetAllowsInference()
    }

    private func suspendForPower(reason: String) {
        guard !powerGuardSuspended else { return }
        markPowerSuspended(reason: reason)
        stopInferenceTelemetry(reason: "power_guard")
        let suspendedPipeline = pipeline
        pipeline = nil
        suspendedPipeline?.beginSuspension()
        clearRouteCallbacks()
        route.stop()
        output.stop()
        output.onFailure = nil
        if session.status != "preparing" { session.status = "ready" }
        onSessionChanged?()
        guard let suspendedPipeline else { return }
        powerSuspensionGeneration += 1
        powerSuspensionTask = Task { await suspendedPipeline.finishSuspension() }
    }

    private func waitForPowerSuspension() async {
        guard let task = powerSuspensionTask else { return }
        let generation = powerSuspensionGeneration
        await task.value
        if generation == powerSuspensionGeneration { powerSuspensionTask = nil }
    }

    private func startInferenceSummaryTask() {
        inferenceSummaryTask?.cancel()
        inferenceSummaryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self, self.session.status == "active", self.wantsActive,
                    let summary = self.inferenceTelemetry.takeSummary()
                else { return }
                self.emitInferenceSummary(summary, kind: "periodic")
            }
        }
    }

    private func stopInferenceTelemetry(reason: String) {
        inferenceSummaryTask?.cancel()
        inferenceSummaryTask = nil
        (separator as? SingInferenceTimingSource)?.inferenceTimingHandler = nil
        guard let summary = inferenceTelemetry.stopSession() else { return }
        emitInferenceSummary(summary, kind: "partial", endReason: reason)
    }

    private func startInferenceTelemetry() {
        inferenceTelemetry.startSession()
        guard let timingSource = separator as? SingInferenceTimingSource else { return }
        let telemetry = inferenceTelemetry
        timingSource.inferenceTimingHandler = { [telemetry] durationMs in
            telemetry.record(durationMs: durationMs)
        }
    }

    private func emitInferenceSummary(
        _ summary: SingInferenceTelemetry.Summary, kind: String, endReason: String? = nil
    ) {
        var metadata = [
            "separator_backend": separator.backend,
            "model_revision": separator.modelRevision,
            "sample_count": String(summary.sampleCount),
            "samples_observed": String(summary.samplesObserved),
            "samples_omitted": String(summary.samplesOmitted),
            "summary_kind": kind,
        ]
        if let endReason { metadata["end_reason"] = endReason }
        if let p50Ms = summary.p50Ms { metadata["inference_p50_ms"] = String(p50Ms) }
        if let p95Ms = summary.p95Ms { metadata["inference_p95_ms"] = String(p95Ms) }
        if let maximumMs = summary.maximumMs { metadata["inference_max_ms"] = String(maximumMs) }
        onLifecycle?(.info, "sing.inference.summary", "Sing inference timing summary", metadata)
    }

    private func markPowerSuspended(reason: String) {
        guard !powerGuardSuspended else { return }
        powerGuardSuspended = true
        powerGuardReason = reason
        preparationGeneration += 1
        onLifecycle?(
            .warning, "sing.power.suspended", "Sing inference suspended by the Host power guard",
            ["occurrence_id": occurrenceId ?? "", "reason": reason])
    }

    private func installRouteCallbacks(for occurrence: String, generation: Int) {
        route.onFailure = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self,
                    self.occurrenceId == occurrence,
                    self.preparationGeneration == generation,
                    self.wantsActive
                else { return }
                self.fail(message)
            }
        }
        route.onDrops = { [weak self] delta in
            guard !delta.isEmpty else { return }
            Task { @MainActor [weak self] in
                guard let self,
                    self.occurrenceId == occurrence,
                    self.preparationGeneration == generation,
                    self.wantsActive,
                    !self.powerGuardSuspended
                else { return }
                self.onLifecycle?(
                    .warning,
                    "sing.capture.dropped",
                    "Core Audio capture discarded audio before Sing separation",
                    [
                        "occurrence_id": occurrence,
                        "ring_dropped_blocks": String(delta.ringBlocks),
                        "ring_dropped_frames": String(delta.ringFrames),
                        "buffer_pool_dropped_blocks": String(delta.bufferPoolBlocks),
                        "buffer_pool_dropped_frames": String(delta.bufferPoolFrames),
                    ])
            }
        }
    }

    private func clearRouteCallbacks() {
        route.onFailure = nil
        route.onDrops = nil
    }
}
