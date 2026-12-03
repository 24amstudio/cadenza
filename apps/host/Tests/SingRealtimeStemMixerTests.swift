import AVFAudio
import Dispatch
import Foundation
import Synchronization
import XCTest

@testable import CadenzaHost

final class SingRealtimeStemMixerTests: XCTestCase {
    func testMixUsesAlignedUnscaledStemAndRampsVocalGain() throws {
        let audioFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let singFormat = SingAudioFormat(sampleRate: 48_000, channelCount: 2)
        let mixState = SingMixState()
        mixState.set(100)
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: singFormat, playbackDelayMs: 0, mixState: mixState))
        let dry = try makeBuffer(format: audioFormat, count: 480, left: 0.4, right: -0.4)
        let vocal = try makeBuffer(
            format: audioFormat,
            left: (0..<480).map { 0.05 + Float($0) * 0.0001 },
            right: (0..<480).map { -0.04 - Float($0) * 0.0001 })
        capture(dry, in: mixer, samplePosition: 0)
        mixer.enqueueStem(singBuffer(vocal), samplePosition: 0)

        let original = render(mixer, count: 240)
        XCTAssertEqual(original.left.last ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(original.right.last ?? 0, -0.4, accuracy: 0.0001)

        mixState.set(0)
        let reduced = render(mixer, count: 240)
        XCTAssertEqual(reduced.left.first ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(reduced.left.last ?? 0, 0.4 - vocal.floatChannelData![0][479], accuracy: 0.0001)
        XCTAssertEqual(reduced.right.last ?? 0, -0.4 - vocal.floatChannelData![1][479], accuracy: 0.0001)
        XCTAssertLessThan(maximumStep(reduced.left, after: 0.4), 0.002)
    }

    func testMissingStemCrossfadesToDryAndReturnsWhenAlignedStemArrives() throws {
        let audioFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let singFormat = SingAudioFormat(sampleRate: 48_000, channelCount: 2)
        let mixState = SingMixState()
        mixState.set(0)
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: singFormat, playbackDelayMs: 0, mixState: mixState))
        let dry = try makeBuffer(format: audioFormat, count: 720, left: 0.4, right: -0.4)
        let firstVocal = try makeBuffer(format: audioFormat, count: 240, left: 0.1, right: -0.2)
        let nextVocal = try makeBuffer(format: audioFormat, count: 240, left: 0.1, right: -0.2)
        capture(dry, in: mixer, samplePosition: 0)
        mixer.enqueueStem(singBuffer(firstVocal), samplePosition: 0)
        mixer.enqueueStem(singBuffer(nextVocal), samplePosition: 480)

        let separated = render(mixer, count: 240)
        let fallback = render(mixer, count: 240)
        let recovered = render(mixer, count: 240)

        XCTAssertEqual(separated.left.last ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertEqual(fallback.left.last ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(recovered.left.last ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertLessThan(maximumStep(fallback.left, after: separated.left.last ?? 0), 0.002)
        XCTAssertLessThan(maximumStep(recovered.left, after: fallback.left.last ?? 0), 0.002)
    }

    func testInitialOutputWaitsForConfiguredSampleDelayWithoutAdvancingTheReadHead() throws {
        let audioFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let singFormat = SingAudioFormat(sampleRate: 48_000, channelCount: 2)
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: singFormat, playbackDelayMs: 10, mixState: SingMixState()))
        let initialDry = try makeBuffer(format: audioFormat, count: 480, left: 0.5, right: -0.5)
        capture(initialDry, in: mixer, samplePosition: 0)

        let waiting = render(mixer, count: 480)
        XCTAssertTrue(waiting.left.allSatisfy { $0 == 0 })
        XCTAssertTrue(waiting.right.allSatisfy { $0 == 0 })

        let nextDry = try makeBuffer(format: audioFormat, count: 240, left: 0.25, right: -0.25)
        capture(nextDry, in: mixer, samplePosition: 480)
        let firstAudible = render(mixer, count: 240)

        XCTAssertEqual(firstAudible.left.last ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(firstAudible.right.last ?? 0, -0.5, accuracy: 0.0001)
    }

    func testAppliedDelayReflectsTheRoundedFrameCount() throws {
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: SingAudioFormat(sampleRate: 44_100, channelCount: 2),
                playbackDelayMs: 1,
                mixState: SingMixState()))

        XCTAssertEqual(mixer.appliedPlaybackDelayMs, Double(44) * 1_000 / 44_100, accuracy: 0.000001)
    }

    func testConcurrentCaptureAndRenderRemainFiniteAcrossRingWrap() throws {
        let audioFormat = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: SingAudioFormat(sampleRate: 48_000, channelCount: 2),
                playbackDelayMs: 0,
                mixState: SingMixState()))
        let framesPerBlock = 512
        let blockCount = 320
        let buffers = try MixerConcurrentScratch(format: audioFormat, frameCapacity: framesPerBlock)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        let renderedFinite = Atomic<Bool>(true)
        let captureQueue = DispatchQueue(label: "SingRealtimeStemMixerTests.capture")
        let renderQueue = DispatchQueue(label: "SingRealtimeStemMixerTests.render")

        finished.enter()
        captureQueue.async {
            started.wait()
            for block in 0..<blockCount {
                buffers.capture(mixer: mixer, block: block, frameCount: framesPerBlock)
            }
            finished.leave()
        }

        finished.enter()
        renderQueue.async {
            started.wait()
            for _ in 0..<blockCount {
                if !buffers.render(mixer: mixer, frameCount: framesPerBlock) {
                    renderedFinite.store(false, ordering: .releasing)
                    break
                }
            }
            finished.leave()
        }

        started.signal()
        started.signal()
        finished.wait()

        XCTAssertTrue(renderedFinite.load(ordering: .acquiring))
    }

    func testSilencedMixerProducesZeroSamples() throws {
        let mixer = try XCTUnwrap(
            SingRealtimeStemMixer(
                format: SingAudioFormat(sampleRate: 48_000, channelCount: 2),
                playbackDelayMs: 0,
                mixState: SingMixState()))
        mixer.silence()
        let rendered = render(mixer, count: 128)

        XCTAssertTrue(rendered.left.allSatisfy { $0 == 0 })
        XCTAssertTrue(rendered.right.allSatisfy { $0 == 0 })
    }

    private func capture(_ buffer: AVAudioPCMBuffer, in mixer: SingRealtimeStemMixer, samplePosition: Int64) {
        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        mixer.captureDry(audioBuffers, frameCount: Int(buffer.frameLength), samplePosition: samplePosition)
    }

    private func singBuffer(_ buffer: AVAudioPCMBuffer) -> SingAudioBuffer {
        SingAudioBuffer(
            format: SingAudioFormat(
                sampleRate: buffer.format.sampleRate,
                channelCount: Int(buffer.format.channelCount)),
            frameCount: Int(buffer.frameLength),
            samples: buffer)
    }

    private func makeBuffer(
        format: AVAudioFormat,
        count: Int,
        left: Float,
        right: Float
    ) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            buffer.floatChannelData![0][index] = left
            buffer.floatChannelData![1][index] = right
        }
        return buffer
    }

    private func makeBuffer(format: AVAudioFormat, left: [Float], right: [Float]) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)))
        buffer.frameLength = AVAudioFrameCount(left.count)
        left.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { buffer.floatChannelData![1].update(from: $0.baseAddress!, count: right.count) }
        return buffer
    }

    private func render(_ mixer: SingRealtimeStemMixer, count: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                mixer.render(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frameCount: count)
            }
        }
        return (left, right)
    }

    private func maximumStep(_ samples: [Float], after previous: Float) -> Float {
        var maximum = abs(samples[0] - previous)
        for index in 1..<samples.count {
            maximum = max(maximum, abs(samples[index] - samples[index - 1]))
        }
        return maximum
    }
}

private final class MixerConcurrentScratch: @unchecked Sendable {
    private let dry: AVAudioPCMBuffer
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let frameCapacity: Int

    init(format: AVAudioFormat, frameCapacity: Int) throws {
        dry = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCapacity)))
        left = .allocate(capacity: frameCapacity)
        right = .allocate(capacity: frameCapacity)
        self.frameCapacity = frameCapacity
        dry.frameLength = AVAudioFrameCount(frameCapacity)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    func capture(mixer: SingRealtimeStemMixer, block: Int, frameCount: Int) {
        let value = Float(block % 100) / 100
        for frame in 0..<frameCount {
            dry.floatChannelData![0][frame] = value
            dry.floatChannelData![1][frame] = -value
        }
        mixer.captureDry(
            UnsafeMutableAudioBufferListPointer(dry.mutableAudioBufferList),
            frameCount: frameCount,
            samplePosition: Int64(block * frameCount))
    }

    func render(mixer: SingRealtimeStemMixer, frameCount: Int) -> Bool {
        guard frameCount <= frameCapacity else { return false }
        mixer.render(left: left, right: right, frameCount: frameCount)
        for frame in 0..<frameCount where !left[frame].isFinite || !right[frame].isFinite {
            return false
        }
        return true
    }
}
