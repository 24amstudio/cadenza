import Foundation

protocol SingInferenceTimingSource: AnyObject {
    var inferenceTimingHandler: (@Sendable (Double) -> Void)? { get set }
}

final class SingInferenceTelemetry: @unchecked Sendable {
    struct Summary: Equatable, Sendable {
        let sampleCount: Int
        let samplesObserved: Int
        let samplesOmitted: Int
        let p50Ms: Double?
        let p95Ms: Double?
        let maximumMs: Double?
    }

    private let maximumSamples: Int
    private let lock = NSLock()
    private var active = false
    private var samples: [Double] = []
    private var samplesObserved = 0

    init(maximumSamples: Int = 512) {
        precondition(maximumSamples > 0)
        self.maximumSamples = maximumSamples
    }

    static func measure<Value>(_ operation: () throws -> Value) rethrows -> (value: Value, durationMs: Double) {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let value = try operation()
        let finishedAt = DispatchTime.now().uptimeNanoseconds
        let elapsedNanoseconds = finishedAt >= startedAt ? finishedAt - startedAt : 0
        return (value, Double(elapsedNanoseconds) / 1_000_000)
    }

    func startSession() {
        lock.lock()
        active = true
        resetSamples()
        lock.unlock()
    }

    func stopSession() -> Summary? {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return nil }
        active = false
        let summary = makeSummary()
        resetSamples()
        return summary.samplesObserved == 0 ? nil : summary
    }

    func record(durationMs: Double) {
        guard durationMs.isFinite, durationMs >= 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard active else { return }
        samplesObserved += 1
        if samples.count == maximumSamples { samples.removeFirst() }
        samples.append(durationMs)
    }

    func takeSummary() -> Summary? {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return nil }
        let summary = makeSummary()
        resetSamples()
        return summary
    }

    private func makeSummary() -> Summary {
        let sortedSamples = samples.sorted()
        return Summary(
            sampleCount: sortedSamples.count,
            samplesObserved: samplesObserved,
            samplesOmitted: samplesObserved - sortedSamples.count,
            p50Ms: Self.nearestRank(0.5, in: sortedSamples),
            p95Ms: Self.nearestRank(0.95, in: sortedSamples),
            maximumMs: sortedSamples.last)
    }

    private func resetSamples() {
        samples.removeAll(keepingCapacity: true)
        samplesObserved = 0
    }

    private static func nearestRank(_ percentile: Double, in sortedSamples: [Double]) -> Double? {
        guard !sortedSamples.isEmpty else { return nil }
        let rank = max(1, Int((Double(sortedSamples.count) * percentile).rounded(.up)))
        return sortedSamples[rank - 1]
    }
}
