import Dispatch
import Synchronization
import XCTest

@testable import CadenzaHost

final class AVAudioSingOutputTests: XCTestCase {
    func testLivenessCheckRunsOnConfiguredQueueAndReportsUnexpectedStopOnce() {
        let queue = DispatchQueue(label: "app.cadence.host.sing.liveness-test")
        let queueKey = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: queueKey, value: true)
        let queueEntered = DispatchSemaphore(value: 0)
        let releaseQueue = DispatchSemaphore(value: 0)
        queue.async {
            queueEntered.signal()
            releaseQueue.wait()
        }
        XCTAssertEqual(queueEntered.wait(timeout: .now() + 1), .success)

        let check = AVAudioSingOutput.LivenessCheck()
        let isActive = Atomic<Bool>(true)
        let engineIsRunning = Atomic<Bool>(false)
        let checkedOnQueue = Atomic<Bool>(false)
        let failureCount = Atomic<Int>(0)
        let failureReported = DispatchSemaphore(value: 0)

        for _ in 0..<3 {
            check.request(
                on: queue,
                isActive: { isActive.load(ordering: .acquiring) },
                engineIsRunning: {
                    checkedOnQueue.store(
                        DispatchQueue.getSpecific(key: queueKey) == true,
                        ordering: .releasing)
                    return engineIsRunning.load(ordering: .acquiring)
                },
                onUnexpectedStop: {
                    failureCount.wrappingAdd(1, ordering: .relaxed)
                    failureReported.signal()
                })
        }

        releaseQueue.signal()
        XCTAssertEqual(failureReported.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(failureCount.load(ordering: .acquiring), 1)
        XCTAssertTrue(checkedOnQueue.load(ordering: .acquiring))
    }
}
