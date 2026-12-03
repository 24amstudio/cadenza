import AVFAudio
import Darwin
import Foundation
import Synchronization

protocol SingAppliedPlaybackDelay: AnyObject {
    var appliedPlaybackDelayMs: Double? { get }
}

final class AVAudioSingOutput: SingOutputSink, SingRealtimeDryCapture, SingAppliedPlaybackDelay, @unchecked Sendable {
    final class LivenessCheck: @unchecked Sendable {
        private let pending = Atomic<Bool>(false)

        func request(
            on queue: DispatchQueue,
            isActive: @escaping @Sendable () -> Bool,
            engineIsRunning: @escaping @Sendable () -> Bool,
            onUnexpectedStop: @escaping @Sendable () -> Void
        ) {
            guard !pending.exchange(true, ordering: .acquiringAndReleasing) else { return }
            queue.async { [self] in
                defer { pending.store(false, ordering: .releasing) }
                guard isActive(), !engineIsRunning() else { return }
                onUnexpectedStop()
            }
        }
    }

    private lazy var engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let remotePlayer = AVAudioPlayerNode()
    private let mixerPointer = Atomic<UnsafeRawPointer?>(nil)
    private let mixerReaders = Atomic<Int>(0)
    private var retainedMixer: SingRealtimeStemMixer?
    private var attached = false
    private var remotePlayerAttached = false
    private let started = Atomic<Bool>(false)
    private let livenessCheck = LivenessCheck()
    private var activeFormat: SingAudioFormat?
    private var playbackDelayMs: Int64 = 0
    private var mixState: SingMixState?
    private var rebuildScheduled = false
    private let failureReported = Atomic<Bool>(false)
    private let failureHandlerLock = NSLock()
    private var failureHandler: (@Sendable (String) -> Void)?
    private var configurationObserver: NSObjectProtocol?

    var onFailure: (@Sendable (String) -> Void)? {
        get { failureHandlerLock.withLock { failureHandler } }
        set { failureHandlerLock.withLock { failureHandler = newValue } }
    }

    var appliedPlaybackDelayMs: Double? {
        guard let mixer = acquireMixer() else { return nil }
        defer { releaseMixer() }
        return mixer.appliedPlaybackDelayMs
    }

    private func observeConfigurationChanges() {
        guard configurationObserver == nil else { return }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.started.load(ordering: .acquiring), !self.rebuildScheduled else { return }
            self.rebuildScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.rebuildScheduled = false
                self?.rebuildAfterConfigurationChange()
            }
        }
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    func start(format: SingAudioFormat) throws {
        try start(format: format, playbackDelayMs: 0, mixState: SingMixState())
    }

    func start(format: SingAudioFormat, playbackDelayMs: Int64) throws {
        try start(format: format, playbackDelayMs: playbackDelayMs, mixState: SingMixState())
    }

    func start(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) throws {
        guard !started.load(ordering: .acquiring), !attached, !remotePlayerAttached else {
            throw SingAudioError.unavailable("The Sing audio output is already running.")
        }
        let audioFormat = try makeFormat(format)
        self.activeFormat = format
        self.playbackDelayMs = max(0, playbackDelayMs)
        self.mixState = mixState
        failureReported.store(false, ordering: .releasing)
        guard
            let mixer = SingRealtimeStemMixer(
                format: format, playbackDelayMs: playbackDelayMs, mixState: mixState)
        else { throw SingAudioError.unavailable("The Sing real-time mixer could not be prepared.") }
        replaceMixer(with: mixer)
        observeConfigurationChanges()
        if !attached {
            let source = AVAudioSourceNode(format: audioFormat) { _, _, frameCount, audioBufferList in
                mixer.render(output: audioBufferList, frameCount: Int(frameCount))
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: audioFormat)
            engine.attach(remotePlayer)
            engine.connect(remotePlayer, to: engine.mainMixerNode, format: audioFormat)
            self.source = source
            attached = true
            remotePlayerAttached = true
        }
        if !started.load(ordering: .acquiring) {
            try engine.start()
            guard engine.isRunning else {
                throw SingAudioError.unavailable("The Sing audio engine did not start.")
            }
            started.store(true, ordering: .releasing)
            remotePlayer.play()
        }
    }

    func captureDry(
        _ buffers: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        samplePosition: Int64
    ) {
        guard let mixer = acquireMixer() else { return }
        defer { releaseMixer() }
        mixer.captureDry(buffers, frameCount: frameCount, samplePosition: samplePosition)
    }

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {
        guard started.load(ordering: .acquiring) else { return }
        requestEngineLivenessCheck()
        guard let mixer = acquireMixer() else { return }
        defer { releaseMixer() }
        mixer.enqueueStem(buffer, samplePosition: samplePosition)
    }

    func enqueue(_ buffer: SingAudioBuffer, hostTime: UInt64) {
        guard started.load(ordering: .acquiring) else { return }
        requestEngineLivenessCheck()
        remotePlayer.scheduleBuffer(
            buffer.samples,
            at: AVAudioTime(hostTime: hostTime),
            options: [],
            completionHandler: nil)
    }

    private func requestEngineLivenessCheck() {
        livenessCheck.request(
            on: .main,
            isActive: { [weak self] in self?.started.load(ordering: .acquiring) ?? false },
            engineIsRunning: { [weak self] in self?.engine.isRunning ?? false },
            onUnexpectedStop: { [weak self] in
                self?.reportFailure("The Sing audio engine stopped unexpectedly.")
            })
    }

    func flush() {
        if let mixer = acquireMixer() {
            mixer.flush()
            releaseMixer()
        }
        guard started.load(ordering: .acquiring) else { return }
        remotePlayer.stop()
        remotePlayer.play()
    }

    func stop() {
        guard configurationObserver != nil else { return }
        engine.stop()
        guard !engine.isRunning else {
            retainedMixer?.silence()
            remotePlayer.stop()
            reportFailure("The Sing audio engine remained running after stop was requested.")
            return
        }
        remotePlayer.stop()
        if let source, attached {
            engine.detach(source)
        }
        if remotePlayerAttached {
            engine.detach(remotePlayer)
        }
        source = nil
        attached = false
        remotePlayerAttached = false
        started.store(false, ordering: .releasing)
        activeFormat = nil
        mixState = nil
        replaceMixer(with: nil)
    }

    private func rebuildAfterConfigurationChange() {
        guard started.load(ordering: .acquiring), let activeFormat, let mixState else { return }
        engine.stop()
        guard !engine.isRunning else {
            retainedMixer?.silence()
            reportFailure("The Sing audio engine remained running after its output route changed.")
            return
        }
        remotePlayer.stop()
        if let source, attached {
            engine.detach(source)
        }
        if remotePlayerAttached {
            engine.detach(remotePlayer)
        }
        source = nil
        attached = false
        remotePlayerAttached = false
        started.store(false, ordering: .releasing)
        do {
            try start(format: activeFormat, playbackDelayMs: playbackDelayMs, mixState: mixState)
        } catch {
            self.activeFormat = nil
            reportFailure("The Sing output route changed and could not be restarted: \(error.localizedDescription)")
        }
    }

    private func acquireMixer() -> SingRealtimeStemMixer? {
        mixerReaders.wrappingAdd(1, ordering: .sequentiallyConsistent)
        guard let pointer = mixerPointer.load(ordering: .sequentiallyConsistent) else {
            releaseMixer()
            return nil
        }
        return Unmanaged<SingRealtimeStemMixer>.fromOpaque(pointer).takeUnretainedValue()
    }

    private func releaseMixer() {
        mixerReaders.wrappingAdd(-1, ordering: .sequentiallyConsistent)
    }

    private func replaceMixer(with mixer: SingRealtimeStemMixer?) {
        let previous = retainedMixer
        retainedMixer = mixer
        let pointer = mixer.map { Unmanaged.passUnretained($0).toOpaque() }
        mixerPointer.store(pointer, ordering: .sequentiallyConsistent)
        while mixerReaders.load(ordering: .sequentiallyConsistent) != 0 {
            sched_yield()
        }
        withExtendedLifetime(previous) {}
    }

    private func reportFailure(_ message: String) {
        guard !failureReported.exchange(true, ordering: .sequentiallyConsistent) else { return }
        let handler = failureHandlerLock.withLock { failureHandler }
        handler?(message)
    }

    private func makeFormat(_ format: SingAudioFormat) throws -> AVAudioFormat {
        guard
            let value = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: format.sampleRate,
                channels: AVAudioChannelCount(format.channelCount),
                interleaved: false
            )
        else {
            throw SingAudioError.unavailable("The Music output format could not be created.")
        }
        return value
    }
}
