import XCTest

@testable import CadenzaHost

final class SingInferenceTelemetryTests: XCTestCase {
    func testSummaryUsesNearestRankPercentilesAndIgnoresInvalidDurations() throws {
        let telemetry = SingInferenceTelemetry()
        telemetry.startSession()
        for durationMs in [10.0, 20.0, 30.0, 100.0, .nan, -.infinity, -1.0] {
            telemetry.record(durationMs: durationMs)
        }

        let summary = try XCTUnwrap(telemetry.takeSummary())

        XCTAssertEqual(summary.sampleCount, 4)
        XCTAssertEqual(summary.samplesObserved, 4)
        XCTAssertEqual(summary.samplesOmitted, 0)
        XCTAssertEqual(summary.p50Ms, 20)
        XCTAssertEqual(summary.p95Ms, 100)
        XCTAssertEqual(summary.maximumMs, 100)
    }

    func testSummaryBoundsRetainedSamplesAndReportsOmittedCount() throws {
        let telemetry = SingInferenceTelemetry(maximumSamples: 3)
        telemetry.startSession()
        for durationMs in [1.0, 2.0, 3.0, 4.0, 5.0] {
            telemetry.record(durationMs: durationMs)
        }

        let summary = try XCTUnwrap(telemetry.takeSummary())

        XCTAssertEqual(summary.sampleCount, 3)
        XCTAssertEqual(summary.samplesObserved, 5)
        XCTAssertEqual(summary.samplesOmitted, 2)
        XCTAssertEqual(summary.p50Ms, 4)
        XCTAssertEqual(summary.p95Ms, 5)
        XCTAssertEqual(summary.maximumMs, 5)
    }

    func testLifecycleSeparatesSummaryWindowsAndStopsRecording() throws {
        let telemetry = SingInferenceTelemetry()
        telemetry.startSession()
        telemetry.record(durationMs: 12)

        let firstWindow = try XCTUnwrap(telemetry.takeSummary())
        telemetry.record(durationMs: 24)
        let finalWindow = try XCTUnwrap(telemetry.stopSession())
        telemetry.record(durationMs: 36)

        XCTAssertEqual(firstWindow.sampleCount, 1)
        XCTAssertEqual(firstWindow.p50Ms, 12)
        XCTAssertEqual(finalWindow.sampleCount, 1)
        XCTAssertEqual(finalWindow.p50Ms, 24)
        XCTAssertNil(telemetry.takeSummary())

        telemetry.startSession()
        let emptyWindow = try XCTUnwrap(telemetry.takeSummary())
        XCTAssertEqual(emptyWindow.sampleCount, 0)
        XCTAssertNil(emptyWindow.p50Ms)
        XCTAssertNil(telemetry.stopSession())
    }

    func testMeasurementUsesMonotonicElapsedTime() {
        let measurement = SingInferenceTelemetry.measure {
            Thread.sleep(forTimeInterval: 0.03)
            return "separated"
        }

        XCTAssertEqual(measurement.value, "separated")
        XCTAssertGreaterThanOrEqual(measurement.durationMs, 20)
    }
}
