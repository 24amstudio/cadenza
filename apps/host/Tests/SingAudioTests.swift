import AVFAudio
import Foundation
import XCTest
import os

@testable import CadenzaHost

final class SingAudioTests: XCTestCase {
    func testRuntimeStatusTracksOffWarmingActiveAndPowerPause() async throws {
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: DelayedSingTestSeparator(), output: SingTestOutput())
        let initialStatus = await coordinator.runtimeStatus
        XCTAssertEqual(initialStatus, SingRuntimeStatus(singState: .off))

        let warmingPublished = DispatchSemaphore(value: 0)
        await MainActor.run {
            coordinator.onSessionChanged = {
                if coordinator.runtimeStatus.singState == .warming { warmingPublished.signal() }
            }
        }
        let preparation = Task { @MainActor in await coordinator.prepare(for: "occurrence") }
        XCTAssertTrue(waitForSignal(warmingPublished, timeout: 1))
        let warmingStatus = await coordinator.runtimeStatus
        XCTAssertEqual(warmingStatus.singState, .warming)
        await preparation.value

        try await coordinator.enable(for: "occurrence")
        let activeStatus = await coordinator.runtimeStatus
        XCTAssertEqual(activeStatus, SingRuntimeStatus(singState: .active))

        await coordinator.setPowerGuard(reason: "thermal_pressure")
        let pausedStatus = await coordinator.runtimeStatus
        XCTAssertEqual(pausedStatus.singState, .pausedThermal)
        XCTAssertEqual(pausedStatus.singPauseReason, "thermal_pressure")

        try await coordinator.disable(for: "occurrence")
        let disabledStatus = await coordinator.runtimeStatus
        XCTAssertEqual(disabledStatus, SingRuntimeStatus(singState: .off))
    }

    func testDefaultBackendIsMLXOutsideProduction() {
        XCTAssertEqual(SingSeparatorFactory.defaultBackend(modelInstalled: false).backend, "mlx-mel-roformer")
    }

    func testCoordinatorRejectsASeparatorThatCannotPrimeForLivePlayback() async {
        let coordinator = await SingCoordinator(
            route: SingTestRoute(),
            separator: SingTestSeparator(latencyMs: 1_001),
            output: SingTestOutput())
        await coordinator.prepare(for: "occurrence")
        let session = await coordinator.session
        XCTAssertEqual(session.status, "failed")
        XCTAssertEqual(session.issue, "The Sing model takes too long to prime for live playback.")
        let runtimeStatus = await coordinator.runtimeStatus
        XCTAssertEqual(runtimeStatus.singState, .off)
    }

    func testCoordinatorCanRetryAfterASeparatorPreparationFailure() async throws {
        let separator = RetryingSingTestSeparator()
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: separator, output: SingTestOutput())

        await coordinator.prepare(for: "occurrence")
        let failed = await coordinator.session
        XCTAssertEqual(failed.status, "failed")
        await coordinator.prepare(for: "occurrence")
        let ready = await coordinator.session
        XCTAssertEqual(ready.status, "ready")
    }

    func testSingStaysActiveAcrossSongChangesAndKeepsTheVocalLevel() async throws {
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "first")
        try await coordinator.enable(for: "first")
        try await coordinator.setVocalPercent(60, for: "first")

        await coordinator.occurrenceChanged(to: "second")
        let follow = await coordinator.followTask
        await follow?.value

        do {
            try await coordinator.setVocalPercent(100, for: "first")
            XCTFail("A vocal update for the previous occurrence must be rejected.")
        } catch {}

        let occurrence = await coordinator.currentOccurrence
        XCTAssertEqual(occurrence, "second")
        let session = await coordinator.session
        XCTAssertEqual(session.status, "active")
        XCTAssertEqual(session.vocalPercent, 60)
        XCTAssertEqual(output.startedVocalLevels, [50, 60])
    }

    func testTurningSingOffStopsFollowingTheNextSong() async throws {
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingTestSeparator(latencyMs: 0), output: SingTestOutput())
        await coordinator.prepare(for: "first")
        try await coordinator.enable(for: "first")
        try await coordinator.disable(for: "first")

        await coordinator.occurrenceChanged(to: "second")
        let follow = await coordinator.followTask
        XCTAssertNil(follow)
        let session = await coordinator.session
        XCTAssertEqual(session.status, "unavailable")
        let occurrence = await coordinator.currentOccurrence
        XCTAssertNil(occurrence)
    }

    func testFreshExplicitSingEnableStartsAtFiftyPercent() async throws {
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.setVocalPercent(24, for: "occurrence")
        try await coordinator.enable(for: "occurrence")

        let session = await coordinator.session
        XCTAssertEqual(session.status, "active")
        XCTAssertEqual(session.vocalPercent, 50)
        XCTAssertEqual(output.startedVocalLevels, [50])
    }

    func testFreshExplicitEnableResetsAPreviouslyChosenVocalLevel() async throws {
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        try await coordinator.setVocalPercent(72, for: "occurrence")
        try await coordinator.disable(for: "occurrence")

        try await coordinator.enable(for: "occurrence")

        let session = await coordinator.session
        XCTAssertEqual(session.status, "active")
        XCTAssertEqual(session.vocalPercent, 50)
        XCTAssertEqual(output.startedVocalLevels, [50, 50])
    }

    func testPlaybackDelayUsesTheAppliedMixerDelay() async throws {
        let output = SingAppliedDelayTestOutput(appliedDelayMs: 37.5)
        let coordinator = await SingCoordinator(
            route: SingTestRoute(),
            separator: SingTestSeparator(latencyMs: 40, playbackDelayMs: 24),
            output: output)
        await coordinator.prepare(for: "occurrence")

        try await coordinator.enable(for: "occurrence")

        let playbackDelayMs = await coordinator.playbackDelayMs
        XCTAssertEqual(output.startedPlaybackDelayMs, 40)
        XCTAssertEqual(playbackDelayMs, 38)
    }

    func testCaptureRouteFailureFailsTheCurrentSingSession() async throws {
        let route = SingTestRoute()
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: output)
        let failureReported = DispatchSemaphore(value: 0)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        await MainActor.run {
            coordinator.onLifecycle = { _, action, _, _ in
                if action == "sing.failed" { failureReported.signal() }
            }
        }

        route.reportFailure("The default audio output changed.")

        XCTAssertTrue(waitForSignal(failureReported, timeout: 1))
        let session = await coordinator.session
        XCTAssertEqual(session.status, "failed")
        XCTAssertEqual(session.issue, "The default audio output changed.")
        XCTAssertNil(route.onFailure)
        XCTAssertNil(route.onDrops)
        XCTAssertNil(output.onFailure)
    }

    func testCaptureRouteDropsReportSeparateRingAndPoolCounts() async throws {
        let route = SingTestRoute()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: SingTestOutput())
        let dropReported = DispatchSemaphore(value: 0)
        let diagnostic = OSAllocatedUnfairLock(initialState: nil as (String, String, [String: String])?)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        await MainActor.run {
            coordinator.onLifecycle = { _, action, message, metadata in
                guard action == "sing.capture.dropped" else { return }
                diagnostic.withLock { $0 = (action, message, metadata) }
                dropReported.signal()
            }
        }

        route.reportDrops(
            SingCaptureDropDelta(ringBlocks: 2, ringFrames: 1_024, bufferPoolBlocks: 3, bufferPoolFrames: 1_536))

        XCTAssertTrue(waitForSignal(dropReported, timeout: 1))
        let event = diagnostic.withLock { $0 }
        XCTAssertEqual(event?.0, "sing.capture.dropped")
        XCTAssertEqual(event?.1, "Core Audio capture discarded audio before Sing separation")
        XCTAssertEqual(event?.2["occurrence_id"], "occurrence")
        XCTAssertEqual(event?.2["ring_dropped_blocks"], "2")
        XCTAssertEqual(event?.2["ring_dropped_frames"], "1024")
        XCTAssertEqual(event?.2["buffer_pool_dropped_blocks"], "3")
        XCTAssertEqual(event?.2["buffer_pool_dropped_frames"], "1536")
    }

    func testCaptureRouteCallbacksAreClearedAndLateEventsAreIgnored() async throws {
        let route = SingTestRoute()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: SingTestOutput())
        let callbackEvents = OSAllocatedUnfairLock(initialState: [String]())
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        let staleFailure = route.onFailure
        let staleDrops = route.onDrops
        await MainActor.run {
            coordinator.onLifecycle = { _, action, _, _ in
                callbackEvents.withLock { $0.append(action) }
            }
        }

        try await coordinator.disable(for: "occurrence")
        XCTAssertNil(route.onFailure)
        XCTAssertNil(route.onDrops)
        staleFailure?("late route failure")
        staleDrops?(SingCaptureDropDelta(ringBlocks: 1, ringFrames: 512, bufferPoolBlocks: 0, bufferPoolFrames: 0))
        try await Task.sleep(for: .milliseconds(100))

        let session = await coordinator.session
        XCTAssertEqual(session.status, "ready")
        XCTAssertTrue(callbackEvents.withLock { $0.isEmpty })
    }

    func testSettingVocalLevelToOneHundredStopsSingAndPublishesInactiveState() async throws {
        let route = SingTestRoute()
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: output)
        let publishedSession = OSAllocatedUnfairLock(initialState: nil as SingSession?)
        await MainActor.run {
            coordinator.onSessionChanged = {
                let value = coordinator.publishedSession
                publishedSession.withLock { $0 = value }
            }
        }
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")

        try await coordinator.setVocalPercent(100, for: "occurrence")

        let session = await coordinator.session
        let runtimeStatus = await coordinator.runtimeStatus
        let playbackDelayMs = await coordinator.playbackDelayMs
        let latestPublishedSession = publishedSession.withLock { $0 }
        XCTAssertEqual(session.status, "ready")
        XCTAssertEqual(session.vocalPercent, 100)
        XCTAssertEqual(runtimeStatus, SingRuntimeStatus(singState: .off))
        XCTAssertEqual(playbackDelayMs, 0)
        XCTAssertEqual(route.stopCount, 2)
        XCTAssertEqual(output.stopCount, 2)
        XCTAssertEqual(latestPublishedSession?.status, "ready")
        XCTAssertEqual(latestPublishedSession?.vocalPercent, 100)
    }

    func testSettingVocalLevelToOneHundredDuringStartupCannotReactivateSing() async throws {
        let route = DelayedStartSingTestRoute()
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "occurrence")
        let enabling = Task { @MainActor in try await coordinator.enable(for: "occurrence") }
        XCTAssertTrue(route.waitUntilStarting())

        try await coordinator.setVocalPercent(100, for: "occurrence")
        do {
            try await enabling.value
            XCTFail("The superseded activation must not report success.")
        } catch {}

        let session = await coordinator.session
        let runtimeStatus = await coordinator.runtimeStatus
        XCTAssertEqual(session.status, "ready")
        XCTAssertEqual(session.vocalPercent, 100)
        XCTAssertEqual(runtimeStatus, SingRuntimeStatus(singState: .off))
        XCTAssertGreaterThanOrEqual(route.stopCount, 3)
        XCTAssertGreaterThanOrEqual(output.stopCount, 2)
    }

    func testPowerGuardSuspendsAndResumesTheSameSingSession() async throws {
        let route = SingTestRoute()
        let separator = SingTestSeparator(latencyMs: 0)
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(route: route, separator: separator, output: output)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        try await coordinator.setVocalPercent(62, for: "occurrence")

        await coordinator.setPowerGuard(reason: "low_power_mode")

        let suspended = await coordinator.session
        let occurrence = await coordinator.currentOccurrence
        let delay = await coordinator.playbackDelayMs
        XCTAssertEqual(suspended.status, "ready")
        XCTAssertEqual(suspended.vocalPercent, 62)
        XCTAssertEqual(occurrence, "occurrence")
        XCTAssertEqual(delay, 0)
        XCTAssertEqual(route.startCount, 1)
        XCTAssertEqual(route.stopCount, 2)
        XCTAssertEqual(output.startCount, 1)
        XCTAssertEqual(output.stopCount, 2)

        await coordinator.setPowerGuard(reason: nil)

        let resumed = await coordinator.session
        XCTAssertEqual(resumed.status, "active")
        XCTAssertEqual(resumed.vocalPercent, 62)
        XCTAssertEqual(separator.prepareCount, 2)
        XCTAssertEqual(route.startCount, 2)
        XCTAssertEqual(output.startCount, 2)
        XCTAssertEqual(output.startedVocalLevels, [50, 62])
    }

    func testPowerSuspensionLeavesMainActorResponsiveDuringInference() async throws {
        let route = SingTestRoute()
        let separator = BlockingSingTestSeparator()
        let coordinator = await SingCoordinator(
            route: route, separator: separator, output: SingTestOutput())
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        route.emit(try centeredTone(hertz: 440))
        XCTAssertTrue(separator.waitUntilProcessing())

        let suspensionPublished = DispatchSemaphore(value: 0)
        await MainActor.run {
            coordinator.onSessionChanged = {
                if coordinator.session.status == "ready" { suspensionPublished.signal() }
            }
        }
        let suspension = Task { await coordinator.setPowerGuard(reason: "thermal_pressure") }
        let didPublishSuspension = waitForSignal(suspensionPublished, timeout: 1)
        let actorResumed = DispatchSemaphore(value: 0)
        let actorTask = Task { @MainActor in
            actorResumed.signal()
        }
        let didResumeActor = waitForSignal(actorResumed, timeout: 0.25)

        separator.releaseProcessing()
        _ = await actorTask.value
        await suspension.value

        XCTAssertTrue(didPublishSuspension)
        XCTAssertTrue(didResumeActor)
        let session = await coordinator.session
        XCTAssertEqual(session.status, "ready")
    }

    func testResumeWaitsForSuspensionAndDisableInvalidatesIt() async throws {
        let route = SingTestRoute()
        let separator = BlockingSingTestSeparator()
        let coordinator = await SingCoordinator(
            route: route, separator: separator, output: SingTestOutput())
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        route.emit(try centeredTone(hertz: 440))
        XCTAssertTrue(separator.waitUntilProcessing())

        let suspensionPublished = DispatchSemaphore(value: 0)
        let resumeStarted = DispatchSemaphore(value: 0)
        await MainActor.run {
            coordinator.onSessionChanged = {
                if coordinator.session.status == "ready" { suspensionPublished.signal() }
            }
            coordinator.onLifecycle = { _, action, _, _ in
                if action == "sing.power.resume.started" { resumeStarted.signal() }
            }
        }
        let suspension = Task { await coordinator.setPowerGuard(reason: "thermal_pressure") }
        XCTAssertTrue(waitForSignal(suspensionPublished, timeout: 1))
        let resume = Task { await coordinator.setPowerGuard(reason: nil) }
        XCTAssertTrue(waitForSignal(resumeStarted, timeout: 1))
        XCTAssertEqual(separator.prepareCount, 1)

        let disableFinished = DispatchSemaphore(value: 0)
        let disable = Task { @MainActor in
            try coordinator.disable(for: "occurrence")
            disableFinished.signal()
        }
        let didDisableBeforeInferenceFinished = waitForSignal(disableFinished, timeout: 0.25)
        separator.releaseProcessing()
        try await disable.value
        await suspension.value
        await resume.value

        XCTAssertTrue(didDisableBeforeInferenceFinished)
        let session = await coordinator.session
        XCTAssertEqual(session.status, "ready")
        XCTAssertEqual(route.startCount, 1)
        XCTAssertEqual(separator.prepareCount, 1)
    }

    func testLateOutputFailureFromSuspendedPipelineIsIgnored() async throws {
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        let staleFailure = await MainActor.run { output.onFailure }
        let failureReported = DispatchSemaphore(value: 0)
        await MainActor.run {
            coordinator.onLifecycle = { _, action, _, _ in
                if action == "sing.failed" { failureReported.signal() }
            }
        }

        await coordinator.setPowerGuard(reason: "thermal_pressure")
        staleFailure?("late audio output failure")
        let didReportFailure = waitForSignal(failureReported, timeout: 0.1)
        let session = await coordinator.session

        XCTAssertFalse(didReportFailure)
        XCTAssertEqual(session.status, "ready")
    }

    func testTurningSingOffWhilePowerSuspendedPreventsResume() async throws {
        let route = SingTestRoute()
        let output = SingTestOutput()
        let coordinator = await SingCoordinator(
            route: route, separator: SingTestSeparator(latencyMs: 0), output: output)
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        await coordinator.setPowerGuard(reason: "low_battery")
        try await coordinator.disable(for: "occurrence")

        await coordinator.setPowerGuard(reason: nil)

        let session = await coordinator.session
        XCTAssertEqual(session.status, "ready")
        XCTAssertEqual(route.startCount, 1)
        XCTAssertEqual(output.startCount, 1)
    }

    func testResumeFailureRemainsVisibleAfterPowerGuardClears() async throws {
        let coordinator = await SingCoordinator(
            route: SingTestRoute(), separator: SingResumeFailingTestSeparator(), output: SingTestOutput())
        await coordinator.prepare(for: "occurrence")
        try await coordinator.enable(for: "occurrence")
        await coordinator.setPowerGuard(reason: "thermal_pressure")

        await coordinator.setPowerGuard(reason: nil)

        let session = await coordinator.session
        XCTAssertEqual(session.status, "failed")
        XCTAssertEqual(session.issue, "resume failed")
    }

    func testStemMixerPreservesInstrumentalAtZeroAndClipsOutput() {
        XCTAssertEqual(SingStemMixer.render(mix: 0.4, vocal: 0.2, vocalPercent: 0), 0.2, accuracy: 0.0001)
        XCTAssertEqual(SingStemMixer.render(mix: 0.4, vocal: 0.2, vocalPercent: 100), 0.4, accuracy: 0.0001)
        XCTAssertEqual(SingStemMixer.render(mix: 1, vocal: -1, vocalPercent: 0), 1, accuracy: 0.0001)
    }

    func testCaptureBufferPoolReturnsAReleasedBufferAndBoundsCapacity() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pool = SingAudioBufferPool(format: format, capacity: 4, count: 1)
        let first = try XCTUnwrap(pool.acquire(frameCount: 2))
        XCTAssertNil(pool.acquire(frameCount: 5))
        XCTAssertNil(pool.acquire(frameCount: 2))
        first.lease.release()
        let second = try XCTUnwrap(pool.acquire(frameCount: 2))
        second.lease.release()
    }

    func testStereoFallbackEmitsItsCenteredMidBandVocalStem() throws {
        let input = try centeredTone(hertz: 1_000)
        let vocal = try StereoCenterSuppressor().process(input)
        XCTAssertGreaterThan(settledRMS(vocal.samples, monoSum: false), 0.9 * settledRMS(input.samples, monoSum: false))
    }

    func testStereoFallbackDryMinusVocalStemKeepsCenteredBass() throws {
        let input = try centeredTone(hertz: 60)
        let vocal = try StereoCenterSuppressor().process(input)
        let original = input.samples.floatChannelData!
        let separated = vocal.samples.floatChannelData!
        let output = try XCTUnwrap(
            AVAudioPCMBuffer(
                pcmFormat: input.samples.format, frameCapacity: input.samples.frameLength))
        output.frameLength = input.samples.frameLength
        for index in 0..<input.frameCount {
            output.floatChannelData![0][index] = SingStemMixer.render(
                mix: original[0][index], vocal: separated[0][index], vocalPercent: 0)
            output.floatChannelData![1][index] = SingStemMixer.render(
                mix: original[1][index], vocal: separated[1][index], vocalPercent: 0)
        }
        XCTAssertGreaterThan(
            settledRMS(output, monoSum: true),
            0.9 * settledRMS(input.samples, monoSum: false))
    }

    func testStereoFallbackPreservesSignalAtFullVocalMix() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        input.frameLength = 1
        input.floatChannelData![0][0] = 0.25
        input.floatChannelData![1][0] = -0.75
        let buffer = SingAudioBuffer(
            format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: input)
        let vocal = try StereoCenterSuppressor().process(buffer)
        XCTAssertEqual(
            SingStemMixer.render(
                mix: 0.25, vocal: vocal.samples.floatChannelData![0][0], vocalPercent: 100),
            0.25,
            accuracy: 0.0001)
        XCTAssertEqual(
            SingStemMixer.render(
                mix: -0.75, vocal: vocal.samples.floatChannelData![1][0], vocalPercent: 100),
            -0.75,
            accuracy: 0.0001)
    }
}

private func centeredTone(hertz: Double) throws -> SingAudioBuffer {
    let frames = 9_600
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
    samples.frameLength = AVAudioFrameCount(frames)
    for index in 0..<frames {
        let value = Float(sin(2 * Double.pi * hertz * Double(index) / 48_000))
        samples.floatChannelData![0][index] = value
        samples.floatChannelData![1][index] = value
    }
    return SingAudioBuffer(
        format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: frames, samples: samples)
}

/// RMS of the second half, after the bass filter has settled.
private func settledRMS(_ samples: AVAudioPCMBuffer, monoSum: Bool) -> Float {
    let frames = Int(samples.frameLength)
    let left = samples.floatChannelData![0]
    let right = samples.floatChannelData![1]
    var total: Float = 0
    for index in frames / 2..<frames {
        let value = monoSum ? (left[index] + right[index]) * 0.5 : left[index]
        total += value * value
    }
    return (total / Float(frames - frames / 2)).squareRoot()
}

private func waitForSignal(_ semaphore: DispatchSemaphore, timeout: TimeInterval) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
}

private final class SingTestRoute: SingCaptureRoute, @unchecked Sendable {
    let format: SingAudioFormat? = SingAudioFormat(sampleRate: 48_000, channelCount: 2)
    let isAvailable = true
    private typealias Receive = @Sendable (SingAudioBuffer) -> Void
    private typealias Failure = @Sendable (String) -> Void
    private typealias Drops = @Sendable (SingCaptureDropDelta) -> Void
    private let state = OSAllocatedUnfairLock(
        initialState: (
            startCount: 0,
            stopCount: 0,
            receive: nil as Receive?,
            onFailure: nil as Failure?,
            onDrops: nil as Drops?
        ))

    var startCount: Int { state.withLock { $0.startCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }
    var onFailure: (@Sendable (String) -> Void)? {
        get { state.withLock { $0.onFailure } }
        set { state.withLock { $0.onFailure = newValue } }
    }
    var onDrops: (@Sendable (SingCaptureDropDelta) -> Void)? {
        get { state.withLock { $0.onDrops } }
        set { state.withLock { $0.onDrops = newValue } }
    }

    func start(_ receive: @escaping @Sendable (SingAudioBuffer) -> Void) async throws {
        state.withLock {
            $0.startCount += 1
            $0.receive = receive
        }
    }

    func stop() {
        state.withLock {
            $0.stopCount += 1
            $0.receive = nil
        }
    }

    func emit(_ buffer: SingAudioBuffer) {
        let receive = state.withLock { $0.receive }
        receive?(buffer)
    }

    func reportFailure(_ message: String) {
        let onFailure = state.withLock { $0.onFailure }
        onFailure?(message)
    }

    func reportDrops(_ delta: SingCaptureDropDelta) {
        let onDrops = state.withLock { $0.onDrops }
        onDrops?(delta)
    }
}

private final class DelayedStartSingTestRoute: SingCaptureRoute, @unchecked Sendable {
    private typealias Receive = @Sendable (SingAudioBuffer) -> Void
    private let started = DispatchSemaphore(value: 0)
    private let state = OSAllocatedUnfairLock(
        initialState: (
            startCount: 0,
            stopCount: 0,
            receive: nil as Receive?
        ))
    let format: SingAudioFormat? = SingAudioFormat(sampleRate: 48_000, channelCount: 2)
    let isAvailable = true

    var startCount: Int { state.withLock { $0.startCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }

    func start(_ receive: @escaping @Sendable (SingAudioBuffer) -> Void) async throws {
        state.withLock { $0.startCount += 1 }
        started.signal()
        try await Task.sleep(for: .milliseconds(150))
        state.withLock { $0.receive = receive }
    }

    func stop() {
        state.withLock {
            $0.stopCount += 1
            $0.receive = nil
        }
    }

    func waitUntilStarting() -> Bool {
        waitForSignal(started, timeout: 1)
    }
}

private final class SingTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test"
    let modelRevision = "test-1"
    let latencyMs: Int64
    let playbackDelayMs: Int64
    private(set) var prepareCount = 0

    init(latencyMs: Int64, playbackDelayMs: Int64 = 0) {
        self.latencyMs = latencyMs
        self.playbackDelayMs = playbackDelayMs
    }

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        prepareCount += 1
        return latencyMs
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }
}

private final class DelayedSingTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test-delayed"
    let modelRevision = "test-delayed-1"

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        try await Task.sleep(for: .milliseconds(100))
        return 0
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }
}

private final class RetryingSingTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test-retry"
    let modelRevision = "test-retry-1"
    private let lock = OSAllocatedUnfairLock(initialState: 0)
    private var attempts = 0

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        let attempt = lock.withLock { _ in
            attempts += 1
            return attempts
        }
        if attempt == 1 { throw SingAudioError.unavailable("temporary model failure") }
        return 0
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }
}

private final class SingTestOutput: SingOutputSink, @unchecked Sendable {
    var onFailure: (@Sendable (String) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var startedVocalLevels: [Int] = []

    func start(format: SingAudioFormat) throws { startCount += 1 }

    func start(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) throws {
        startCount += 1
        startedVocalLevels.append(mixState.get())
    }

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {}

    func stop() { stopCount += 1 }
}

private final class SingAppliedDelayTestOutput: SingOutputSink, SingAppliedPlaybackDelay, @unchecked Sendable {
    var onFailure: (@Sendable (String) -> Void)?
    let appliedPlaybackDelayMs: Double?
    private(set) var startedPlaybackDelayMs: Int64?

    init(appliedDelayMs: Double) {
        appliedPlaybackDelayMs = appliedDelayMs
    }

    func start(format: SingAudioFormat) throws {}

    func start(format: SingAudioFormat, playbackDelayMs: Int64, mixState: SingMixState) throws {
        startedPlaybackDelayMs = playbackDelayMs
    }

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {}

    func stop() {}
}

private final class SingResumeFailingTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test-resume-failure"
    let modelRevision = "test-resume-failure-1"
    private let prepareCount = OSAllocatedUnfairLock(initialState: 0)

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        let shouldFail = prepareCount.withLock { count in
            count += 1
            return count == 2
        }
        if shouldFail { throw SingAudioError.unavailable("resume failed") }
        return 0
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }
}

private final class BlockingSingTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test-blocking"
    let modelRevision = "test-blocking-1"
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private let preparations = OSAllocatedUnfairLock(initialState: 0)

    var prepareCount: Int { preparations.withLock { $0 } }

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        preparations.withLock { $0 += 1 }
        return 0
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer {
        entered.signal()
        release.wait()
        return input
    }

    func waitUntilProcessing() -> Bool {
        waitForSignal(entered, timeout: 2)
    }

    func releaseProcessing() {
        release.signal()
    }
}
