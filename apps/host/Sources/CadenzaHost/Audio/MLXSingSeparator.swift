import AVFAudio
import Foundation
import MLX
import SwiftRoFormer

/// Apple Silicon Mel-RoFormer backend for live Sing processing.
///
/// The MIT-licensed MLX checkpoint is downloaded on request by the Sing model manager, verified, and loaded from
/// Application Support. The model is never bundled in the app or fetched while Sing is preparing.
/// A one-second rolling window bounds steady-state processing latency; model
/// preparation and native real-time performance are measured separately.
final class MLXSingSeparator: SingStreamingSeparator, SingInferenceTimingSource, @unchecked Sendable {
    let backend = "mlx-mel-roformer"

    private static let modelRepository = "mlx-community/mel-roformer-kim-vocal-2-mlx"
    private static let modelCommit = "64cbfcb004e39430e5f584552c05949440ec39ce"
    var modelRevision: String { "\(Self.modelRepository)@\(Self.modelCommit)" }

    private let windowFrames = 44_100
    // Non-overlapping windows: each window only has to finish within its own duration.
    // Overlap processed every second of audio twice, which the live budget cannot absorb.
    private let stepFrames = 44_100
    private let delayLock = NSLock()
    private let inferenceTimingHandlerLock = NSLock()
    // Smoothed time to process one streaming window. Written on the DSP queue and read on the MainActor.
    private var smoothedWindowMs: Double?
    private var model: MelRoFormer?
    private var left: [Float] = []
    private var right: [Float] = []
    private var overlapLeft: [Float] = []
    private var overlapRight: [Float] = []
    private var streamFormat: AVAudioFormat?
    private var streamSingFormat: SingAudioFormat?
    private var nextOutputSamplePosition: Int64?
    private var expectedInputSamplePosition: Int64?
    private var measuredPrimeLatencyMs: Int64?
    private var inferenceTimingHandlerValue: (@Sendable (Double) -> Void)?

    var inferenceTimingHandler: (@Sendable (Double) -> Void)? {
        get {
            inferenceTimingHandlerLock.lock()
            defer { inferenceTimingHandlerLock.unlock() }
            return inferenceTimingHandlerValue
        }
        set {
            inferenceTimingHandlerLock.lock()
            inferenceTimingHandlerValue = newValue
            inferenceTimingHandlerLock.unlock()
        }
    }

    func prepare(format: SingAudioFormat) async throws -> Int64 {
        guard format.channelCount == 2 else {
            throw SingAudioError.unavailable("The MLX separator requires stereo Music output.")
        }
        guard format.sampleRate > 0 else {
            throw SingAudioError.unavailable("The MLX separator received an invalid Music sample rate.")
        }
        if model == nil {
            do {
                model = try loadInstalledModel()
            } catch SingAudioError.modelNotInstalled {
                throw SingAudioError.modelNotInstalled
            } catch {
                throw SingAudioError.unavailable(
                    "The local Mel-RoFormer model could not be loaded: \(error.localizedDescription)")
            }
        }
        if measuredPrimeLatencyMs == nil {
            measuredPrimeLatencyMs = try measurePrimeLatency()
        }
        resetStream()
        return measuredPrimeLatencyMs ?? 0
    }

    /// Loads only the model the Sing model manager installed and verified. Preparing Sing never downloads.
    private func loadInstalledModel() throws -> MelRoFormer {
        let location = SingModelLocation.standard()
        guard location.installedReceipt() != nil else {
            throw SingAudioError.modelNotInstalled
        }
        return try loadModel(from: location.installedDirectory)
    }

    private func loadModel(from directory: URL) throws -> MelRoFormer {
        let configURL = directory.appendingPathComponent("config.json")
        let weightsURL = directory.appendingPathComponent("model.safetensors")
        guard FileManager.default.fileExists(atPath: configURL.path),
            FileManager.default.fileExists(atPath: weightsURL.path)
        else {
            throw SingAudioError.unavailable("The pinned Sing model snapshot is incomplete.")
        }
        let configData = try Data(contentsOf: configURL)
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: configData)
        guard manifest.checkpointFamily == "kim_vocal_2",
            manifest.sampleRate == 44_100,
            manifest.dim == 384,
            manifest.depth == 6,
            manifest.heads == 8,
            manifest.dimHead == 64,
            manifest.numBands == 60,
            manifest.nFFT == 2_048,
            manifest.hopLength == 441,
            manifest.maskEstimatorDepth == 2
        else {
            throw SingAudioError.unavailable("The pinned Sing model has an unsupported configuration.")
        }
        let loaded = MelRoFormer(config: .kimVocal2)
        try WeightLoader.loadWeights(into: loaded, from: weightsURL)
        return loaded
    }

    private func measurePrimeLatency() throws -> Int64 {
        let channel = [Float](repeating: 0, count: windowFrames)
        let measurement = try SingInferenceTelemetry.measure { try infer(left: channel, right: channel) }
        return Int64(max(1, measurement.durationMs.rounded()))
    }

    private struct ModelManifest: Decodable {
        let checkpointFamily: String
        let sampleRate: Double
        let dim: Int
        let depth: Int
        let heads: Int
        let dimHead: Int
        let numBands: Int
        let nFFT: Int
        let hopLength: Int
        let maskEstimatorDepth: Int

        enum CodingKeys: String, CodingKey {
            case checkpointFamily = "checkpoint_family"
            case sampleRate = "sample_rate"
            case dim
            case depth
            case heads
            case dimHead = "dim_head"
            case numBands = "num_bands"
            case nFFT = "n_fft"
            case hopLength = "hop_length"
            case maskEstimatorDepth = "mask_estimator_depth"
        }
    }

    func process(_ input: SingAudioBuffer) throws -> SingAudioBuffer {
        guard model != nil else {
            throw SingAudioError.unavailable("The MLX separator is not prepared.")
        }
        guard input.format.channelCount == 2,
            let channels = input.samples.floatChannelData
        else {
            throw SingAudioError.unavailable("The MLX separator received an unsupported audio buffer.")
        }
        let count = input.frameCount
        let sourceLeft = Array(UnsafeBufferPointer(start: channels[0], count: count))
        let sourceRight = Array(UnsafeBufferPointer(start: channels[1], count: count))
        let sourceWindow = sourceWindowFrames(sampleRate: input.format.sampleRate)
        guard count <= sourceWindow else {
            throw SingAudioError.unavailable("The MLX separator received an oversized audio block.")
        }
        let paddedLeft = sourceLeft + Array(repeating: 0, count: sourceWindow - count)
        let paddedRight = sourceRight + Array(repeating: 0, count: sourceWindow - count)
        let vocals = try infer(
            left: resample(paddedLeft, to: windowFrames), right: resample(paddedRight, to: windowFrames))
        let sourceVocalsLeft = resample(vocals.left, to: sourceWindow)
        let sourceVocalsRight = resample(vocals.right, to: sourceWindow)
        return try makeBuffer(
            left: Array(sourceVocalsLeft.prefix(count)),
            right: Array(sourceVocalsRight.prefix(count)),
            format: input.samples.format,
            singFormat: input.format,
            samplePosition: input.samplePosition)
    }

    func processStreaming(_ input: SingAudioBuffer, samplePosition: Int64) throws -> [SingAudioBuffer] {
        guard model != nil else {
            throw SingAudioError.unavailable("The MLX separator is not prepared.")
        }
        guard input.format.channelCount == 2,
            let channels = input.samples.floatChannelData
        else {
            throw SingAudioError.unavailable("The MLX separator received an unsupported audio buffer.")
        }
        if let streamFormat,
            streamFormat.sampleRate != input.samples.format.sampleRate
                || streamFormat.channelCount != input.samples.format.channelCount
        {
            throw SingAudioError.unavailable("The MLX separator received a changing audio format.")
        }
        if let expectedInputSamplePosition, expectedInputSamplePosition != samplePosition {
            resetStream()
        }
        streamFormat = input.samples.format
        streamSingFormat = input.format
        if nextOutputSamplePosition == nil { nextOutputSamplePosition = samplePosition }
        expectedInputSamplePosition = samplePosition + Int64(input.frameCount)
        left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: input.frameCount))
        right.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: input.frameCount))

        var result: [SingAudioBuffer] = []
        let sourceWindow = sourceWindowFrames(sampleRate: input.format.sampleRate)
        let sourceStep = sourceStepFrames(sampleRate: input.format.sampleRate)
        while left.count >= sourceWindow {
            let sourceLeft = Array(left.prefix(sourceWindow))
            let sourceRight = Array(right.prefix(sourceWindow))
            let vocals = try infer(
                left: resample(sourceLeft, to: windowFrames),
                right: resample(sourceRight, to: windowFrames))
            let sourceVocalsLeft = resample(vocals.left, to: sourceWindow)
            let sourceVocalsRight = resample(vocals.right, to: sourceWindow)
            let outputLeft = blend(sourceVocalsLeft, overlap: overlapLeft, count: sourceStep)
            let outputRight = blend(sourceVocalsRight, overlap: overlapRight, count: sourceStep)
            result.append(
                try makeBuffer(
                    left: outputLeft,
                    right: outputRight,
                    format: input.samples.format,
                    singFormat: input.format,
                    samplePosition: nextOutputSamplePosition))
            nextOutputSamplePosition = (nextOutputSamplePosition ?? samplePosition) + Int64(sourceStep)
            overlapLeft = Array(sourceVocalsLeft.dropFirst(sourceStep))
            overlapRight = Array(sourceVocalsRight.dropFirst(sourceStep))
            left.removeFirst(sourceStep)
            right.removeFirst(sourceStep)
        }
        return result
    }

    func finishStreaming() throws -> [SingAudioBuffer] {
        guard let model, !left.isEmpty, let format = streamFormat, let singFormat = streamSingFormat else {
            resetStream()
            return []
        }
        let residualCount = left.count
        let sourceWindow = sourceWindowFrames(sampleRate: singFormat.sampleRate)
        let sourceStep = sourceStepFrames(sampleRate: singFormat.sampleRate)
        let paddedLeft = left + Array(repeating: 0, count: max(0, sourceWindow - residualCount))
        let paddedRight = right + Array(repeating: 0, count: max(0, sourceWindow - residualCount))
        var output: [SingAudioBuffer] = []
        let vocals = try infer(
            model: model, left: resample(paddedLeft, to: windowFrames),
            right: resample(paddedRight, to: windowFrames))
        let sourceVocalsLeft = resample(vocals.left, to: sourceWindow)
        let sourceVocalsRight = resample(vocals.right, to: sourceWindow)
        let firstCount = min(sourceStep, residualCount)
        let firstLeft = (0..<firstCount).map { index in
            overlapLeft.isEmpty ? sourceVocalsLeft[index] : (overlapLeft[index] + sourceVocalsLeft[index]) * 0.5
        }
        let firstRight = (0..<firstCount).map { index in
            overlapRight.isEmpty ? sourceVocalsRight[index] : (overlapRight[index] + sourceVocalsRight[index]) * 0.5
        }
        let remainingLeft = Array(sourceVocalsLeft[firstCount..<residualCount])
        let remainingRight = Array(sourceVocalsRight[firstCount..<residualCount])
        let finalLeft = firstLeft + remainingLeft
        let finalRight = firstRight + remainingRight
        output.append(
            try makeBuffer(
                left: finalLeft,
                right: finalRight,
                format: format,
                singFormat: singFormat,
                samplePosition: nextOutputSamplePosition))
        resetStream()
        return output
    }

    /// A one-second window plus the time to process it. Output lags the Music timeline by this amount.
    var playbackDelayMs: Int64 {
        delayLock.lock()
        defer { delayLock.unlock() }
        return 1_000 + Int64((smoothedWindowMs ?? 1_000).rounded())
    }

    func discardStreamingState() {
        resetStream()
    }

    private func recordWindowTime(elapsedMs: Double) {
        delayLock.lock()
        defer { delayLock.unlock() }
        smoothedWindowMs = smoothedWindowMs.map { $0 * 0.8 + elapsedMs * 0.2 } ?? elapsedMs
    }

    private func infer(left: [Float], right: [Float]) throws -> (left: [Float], right: [Float]) {
        guard let model else { throw SingAudioError.unavailable("The MLX separator is not prepared.") }
        return try infer(model: model, left: left, right: right)
    }

    private func infer(
        model: MelRoFormer, left: [Float], right: [Float]
    ) throws -> (left: [Float], right: [Float]) {
        let measurement = SingInferenceTelemetry.measure {
            let audio = stacked(
                [
                    MLXArray(left), MLXArray(right),
                ],
                axis: 0
            ).expandedDimensions(axis: 0)
            let separated = model(audio)
            MLX.eval(separated)
            let outputLeft = separated[0, 0, 0..<left.count].asArray(Float.self)
            let outputRight = separated[0, 1, 0..<right.count].asArray(Float.self)
            return (outputLeft, outputRight)
        }
        recordWindowTime(elapsedMs: measurement.durationMs)
        inferenceTimingHandler?(measurement.durationMs)
        return measurement.value
    }

    private func blend(_ vocals: [Float], overlap: [Float], count: Int) -> [Float] {
        guard !overlap.isEmpty else { return Array(vocals.prefix(count)) }
        return (0..<count).map { index in (overlap[index] + vocals[index]) * 0.5 }
    }

    private func sourceWindowFrames(sampleRate: Double) -> Int {
        max(2, Int((Double(windowFrames) * sampleRate / 44_100).rounded()))
    }

    private func sourceStepFrames(sampleRate: Double) -> Int {
        max(1, Int((Double(stepFrames) * sampleRate / 44_100).rounded()))
    }

    private func resample(_ values: [Float], to count: Int) -> [Float] {
        guard values.count != count else { return values }
        guard count > 1, values.count > 1 else {
            return Array(repeating: values.first ?? 0, count: count)
        }
        let scale = Double(values.count - 1) / Double(count - 1)
        return (0..<count).map { index in
            let position = Double(index) * scale
            let lower = Int(position.rounded(.down))
            let upper = min(lower + 1, values.count - 1)
            let fraction = Float(position - Double(lower))
            return values[lower] + (values[upper] - values[lower]) * fraction
        }
    }

    private func makeBuffer(
        left: [Float],
        right: [Float],
        format: AVAudioFormat,
        singFormat: SingAudioFormat,
        samplePosition: Int64?
    ) throws -> SingAudioBuffer {
        guard left.count == right.count,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(left.count)),
            let channels = buffer.floatChannelData
        else { throw SingAudioError.unavailable("The MLX output format could not be created.") }
        buffer.frameLength = AVAudioFrameCount(left.count)
        left.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: left.count) }
        right.withUnsafeBufferPointer { channels[1].update(from: $0.baseAddress!, count: right.count) }
        return SingAudioBuffer(
            format: singFormat, frameCount: left.count, samples: buffer, samplePosition: samplePosition)
    }

    func unload() {
        guard model != nil else { return }
        model = nil
        resetStream()
        Memory.clearCache()
    }

    private func resetStream() {
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        overlapLeft.removeAll(keepingCapacity: true)
        overlapRight.removeAll(keepingCapacity: true)
        streamFormat = nil
        streamSingFormat = nil
        nextOutputSamplePosition = nil
        expectedInputSamplePosition = nil
    }
}
