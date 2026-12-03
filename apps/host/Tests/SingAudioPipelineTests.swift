import AVFAudio
import Foundation
import XCTest

@testable import CadenzaHost

final class SingAudioPipelineTests: XCTestCase {
    func testPipelineProcessesBuffersOffCallbackAndStopsAcceptingAfterStop() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        samples.frameLength = 1
        let input = SingAudioBuffer(
            format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples)
        let output = PipelineTestOutput()
        let pipeline = SingAudioPipeline(
            separator: PipelineTestSeparator(),
            output: output,
            onFailure: { _ in XCTFail("The pass-through separator should not fail.") })

        let processed = expectation(description: "processed buffer")
        output.onEnqueue = { processed.fulfill() }
        pipeline.start()
        pipeline.submit(input)
        wait(for: [processed], timeout: 1)
        pipeline.stop()
        let count = output.count
        pipeline.submit(input)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(output.count, count)
    }

    func testPipelineFlushesStreamingSeparatorBeforeStoppingOutput() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        samples.frameLength = 1
        let input = SingAudioBuffer(
            format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples)
        let output = PipelineTestOutput()
        let pipeline = SingAudioPipeline(
            separator: PipelineStreamingTestSeparator(),
            output: output,
            onFailure: { _ in XCTFail("The streaming separator should not fail.") })

        pipeline.start()
        pipeline.submit(input)
        pipeline.stop()

        XCTAssertEqual(output.count, 1)
    }

    func testPipelineReportsStreamingFlushFailure() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        samples.frameLength = 1
        let input = SingAudioBuffer(
            format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples)
        let output = PipelineTestOutput()
        let failure = expectation(description: "flush failure")
        let pipeline = SingAudioPipeline(
            separator: PipelineFailingFlushSeparator(),
            output: output,
            onFailure: { _ in failure.fulfill() })

        pipeline.start()
        pipeline.submit(input)
        pipeline.stop()

        wait(for: [failure], timeout: 1)
        XCTAssertEqual(output.count, 0)
    }

    func testPipelineKeepsEveryBlockWhileStreamingSeparatorIsBusy() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let output = PipelineTestOutput()
        let separator = PipelineGatedSeparator()
        let pipeline = SingAudioPipeline(
            separator: separator,
            output: output,
            onFailure: { _ in XCTFail("The gated separator should not fail.") })

        pipeline.start()
        for _ in 0..<8 {
            let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
            samples.frameLength = 1
            pipeline.submit(
                SingAudioBuffer(
                    format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples))
        }
        separator.release()
        pipeline.stop()

        XCTAssertEqual(output.count, 8)
    }

    func testPipelineReportsCaptureDropWhenPendingLimitIsReached() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let separator = PipelineGatedSeparator()
        let output = PipelineTestOutput()
        let dropped = DispatchSemaphore(value: 0)
        let pipeline = SingAudioPipeline(
            separator: separator,
            output: output,
            onFailure: { _ in XCTFail("The gated separator should not fail.") },
            onInputDropped: { dropped.signal() })

        pipeline.start()
        for _ in 0...(SingAudioBufferPool.captureBlockCount + 2) {
            let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
            samples.frameLength = 1
            pipeline.submit(
                SingAudioBuffer(
                    format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples))
        }

        XCTAssertEqual(dropped.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(dropped.wait(timeout: .now() + 0.05), .timedOut)
        separator.release()
        pipeline.stop()
    }

    func testFlushDropsOutputOfBuffersSubmittedBeforeTheFlush() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        func sample() throws -> SingAudioBuffer {
            let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
            samples.frameLength = 1
            return SingAudioBuffer(
                format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples)
        }
        let output = PipelineTestOutput()
        let separator = PipelineGatedSeparator()
        let pipeline = SingAudioPipeline(
            separator: separator,
            output: output,
            onFailure: { _ in XCTFail("The gated separator should not fail.") })

        pipeline.start()
        pipeline.submit(try sample())
        pipeline.flush()
        separator.release()
        pipeline.submit(try sample())
        pipeline.stop()

        XCTAssertEqual(output.count, 1)
    }

    func testSuspensionDiscardsInFlightStreamingWorkWithoutFinishingTheStream() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        samples.frameLength = 1
        let input = SingAudioBuffer(
            format: SingAudioFormat(sampleRate: 48_000, channelCount: 2), frameCount: 1, samples: samples)
        let separator = PipelineSuspensionTestSeparator()
        let output = PipelineTestOutput()
        let pipeline = SingAudioPipeline(
            separator: separator,
            output: output,
            onFailure: { _ in XCTFail("The streaming separator should not fail.") })

        pipeline.start()
        pipeline.submit(input)
        XCTAssertTrue(waitForPipelineSignal(separator.started))
        pipeline.beginSuspension()
        separator.release()
        await pipeline.finishSuspension()

        XCTAssertEqual(output.count, 0)
        XCTAssertEqual(separator.finishCount, 0)
        XCTAssertTrue(separator.discarded)
    }
}

private func waitForPipelineSignal(_ semaphore: DispatchSemaphore) -> Bool {
    semaphore.wait(timeout: .now() + 1) == .success
}

private final class PipelineTestSeparator: SingSeparator, @unchecked Sendable {
    let backend = "test"
    let modelRevision = "test-1"

    func prepare(format: SingAudioFormat) async throws -> Int64 { 0 }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }
}

private class PipelineStreamingTestSeparator: SingStreamingSeparator, @unchecked Sendable {
    let backend = "test-streaming"
    let modelRevision = "test-streaming-1"
    private var pending: SingAudioBuffer?

    func prepare(format: SingAudioFormat) async throws -> Int64 { 0 }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }

    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer] {
        pending = input
        return []
    }

    func finishStreaming() throws -> [SingAudioBuffer] {
        defer { pending = nil }
        return pending.map { [$0] } ?? []
    }
}

private final class PipelineFailingFlushSeparator: SingStreamingSeparator, @unchecked Sendable {
    let backend = "test-failing-streaming"
    let modelRevision = "test-failing-streaming-1"

    func prepare(format: SingAudioFormat) async throws -> Int64 { 0 }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }

    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer] {
        []
    }

    func finishStreaming() throws -> [SingAudioBuffer] {
        throw SingAudioError.unavailable("flush failed")
    }
}

/// Holds its first streaming call until released, so a test can flush while that buffer is still in flight.
private final class PipelineGatedSeparator: SingStreamingSeparator, @unchecked Sendable {
    let backend = "test-gated"
    let modelRevision = "test-gated-1"
    private let gate = DispatchSemaphore(value: 0)
    private var holdsFirstCall = true

    func release() { gate.signal() }

    func prepare(format: SingAudioFormat) async throws -> Int64 { 0 }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }

    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer] {
        if holdsFirstCall {
            holdsFirstCall = false
            gate.wait()
        }
        return [input]
    }

    func finishStreaming() throws -> [SingAudioBuffer] { [] }
}

private final class PipelineSuspensionTestSeparator: SingStreamingSeparator, @unchecked Sendable {
    let backend = "test-suspension"
    let modelRevision = "test-suspension-1"
    let started = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    private var pending: SingAudioBuffer?
    private(set) var finishCount = 0
    private(set) var discarded = false

    func release() { gate.signal() }

    func prepare(format: SingAudioFormat) async throws -> Int64 { 0 }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer { input }

    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer] {
        started.signal()
        gate.wait()
        pending = input
        return [input]
    }

    func finishStreaming() throws -> [SingAudioBuffer] {
        finishCount += 1
        defer { pending = nil }
        return pending.map { [$0] } ?? []
    }

    func discardStreamingState() {
        pending = nil
        discarded = true
    }
}

private final class PipelineTestOutput: SingOutputSink, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var count = 0
    var onEnqueue: (() -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    func start(format: SingAudioFormat) throws {}

    func enqueueStem(_ buffer: SingAudioBuffer, samplePosition: Int64) {
        lock.lock()
        count += 1
        let callback = onEnqueue
        lock.unlock()
        callback?()
    }

    func stop() {}
}
