import XCTest
import Foundation
@testable import Perception

final class LatestFrameWorkerTests: XCTestCase {
    func testASlowHandlerSeesOnlyTheNewestValuesAndNothingQueuesUp() {
        let queue = DispatchQueue(label: "test.worker")
        let seen = NSMutableArray()
        let first = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let done = expectation(description: "last value handled")
        let worker = LatestFrameWorker<Int>(queue: queue) { value in
            seen.add(value)
            if value == 0 { first.signal(); release.wait() }
            if value == 999 { done.fulfill() }
        }
        worker.submit(0)
        first.wait()
        for value in 1...999 { worker.submit(value) }
        release.signal()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(seen as? [Int], [0, 999], "values 1…998 were replaced before the handler could take them")
        let counts = worker.counts
        XCTAssertEqual(counts.dropped, 998)
        XCTAssertEqual(counts.processed + counts.dropped, 1000)
    }

    func testEveryValueIsHandledWhenTheHandlerKeepsUp() {
        let queue = DispatchQueue(label: "test.worker.fast")
        let lock = NSLock()
        var seen: [Int] = []
        let done = expectation(description: "all handled")
        let worker = LatestFrameWorker<Int>(queue: queue) { value in
            lock.lock(); seen.append(value); let count = seen.count; lock.unlock()
            if count == 50 { done.fulfill() }
        }
        for value in 0..<50 {
            worker.submit(value)
            while worker.counts.processed < value + 1 { Thread.sleep(forTimeInterval: 0.0005) }
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(seen, Array(0..<50)); XCTAssertEqual(worker.counts.dropped, 0)
    }

    func testDiscardingForgetsTheWaitingValue() {
        let queue = DispatchQueue(label: "test.worker.discard")
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var seen: [Int] = []
        let worker = LatestFrameWorker<Int>(queue: queue) { value in
            lock.lock(); seen.append(value); lock.unlock()
            if value == 1 { started.signal(); release.wait() }
        }
        worker.submit(1); started.wait()
        worker.submit(2); worker.discardPending()
        release.signal()
        queue.sync {}
        lock.lock(); XCTAssertEqual(seen, [1]); lock.unlock()
    }
}

final class QualityGovernorTests: XCTestCase {
    func testFullQualityWhenCoolAndOnPower() {
        var governor = QualityGovernor(requested: .hd720)
        let quality = governor.update(thermal: .nominal, lowPowerMode: false, at: 0)
        XCTAssertEqual(quality, CaptureQuality(resolution: .hd720, maxFPS: 60, level: 0))
    }

    func testHeatStepsDownImmediatelyThroughFrameRateThenResolution() {
        var governor = QualityGovernor(requested: .hd720)
        XCTAssertEqual(governor.update(thermal: .fair, lowPowerMode: false, at: 1), CaptureQuality(resolution: .hd720, maxFPS: 30, level: 1))
        XCTAssertEqual(governor.update(thermal: .serious, lowPowerMode: false, at: 2), CaptureQuality(resolution: .vga, maxFPS: 24, level: 2))
        XCTAssertEqual(governor.update(thermal: .critical, lowPowerMode: false, at: 3), CaptureQuality(resolution: .vga, maxFPS: 15, level: 3))
    }

    func testLowPowerModeDropsToTheReducedProfileEvenWhenCool() {
        var governor = QualityGovernor(requested: .hd720)
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: true, at: 0).level, 2)
        XCTAssertEqual(QualityGovernor.targetLevel(thermal: .critical, lowPowerMode: true), 3)
    }

    func testRecoveryWaitsAndThenClimbsOneLevelAtATime() {
        var governor = QualityGovernor(requested: .hd720, recoveryDelay: 20)
        governor.update(thermal: .critical, lowPowerMode: false, at: 0)
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 10).level, 3, "cooled for only 10 s")
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 30).level, 2)
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 40).level, 2, "a fresh 20 s is needed for the next step")
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 50).level, 1)
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 70).level, 0)
    }

    func testRelapseDuringRecoveryResetsTheClock() {
        var governor = QualityGovernor(requested: .vga, recoveryDelay: 20)
        governor.update(thermal: .serious, lowPowerMode: false, at: 0)
        governor.update(thermal: .nominal, lowPowerMode: false, at: 5)
        XCTAssertEqual(governor.update(thermal: .serious, lowPowerMode: false, at: 15).level, 2)
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 30).level, 2, "recovery restarted at 30")
        XCTAssertEqual(governor.update(thermal: .nominal, lowPowerMode: false, at: 51).level, 1)
    }

    func testResolutionDimensions() {
        XCTAssertEqual(CaptureResolution.vga.width, 640); XCTAssertEqual(CaptureResolution.hd720.height, 720)
    }
}

final class DelegateSelectionTests: XCTestCase {
    private struct Unsupported: LocalizedError { var errorDescription: String? { "Metal device not available" } }

    func testAutomaticUsesTheGPUWhenItWorks() throws {
        let (tracker, outcome) = try DelegateSelection.create(.automatic) { $0 }
        XCTAssertEqual(tracker, .gpu)
        XCTAssertEqual(outcome, DelegateOutcome(active: .gpu, fallbackReason: nil))
    }

    func testAutomaticFallsBackToTheCPUAndSaysWhy() throws {
        var attempts: [TrackerDelegate] = []
        let (tracker, outcome) = try DelegateSelection.create(.automatic) { delegate -> TrackerDelegate in
            attempts.append(delegate)
            if delegate == .gpu { throw Unsupported() }
            return delegate
        }
        XCTAssertEqual(tracker, .cpu); XCTAssertEqual(attempts, [.gpu, .cpu])
        XCTAssertEqual(outcome.active, .cpu); XCTAssertEqual(outcome.fallbackReason, "Metal device not available")
        XCTAssertEqual(outcome.summary, "CPU (GPU unavailable: Metal device not available)")
    }

    func testExplicitPreferencesDoNotFallBack() throws {
        var attempts: [TrackerDelegate] = []
        _ = try DelegateSelection.create(.cpu) { attempts.append($0); return $0 }
        XCTAssertEqual(attempts, [.cpu])
        XCTAssertThrowsError(try DelegateSelection.create(.gpu) { _ in throw Unsupported() })
    }

    private func marker() -> GPUProbeMarker {
        GPUProbeMarker(url: FileManager.default.temporaryDirectory.appendingPathComponent("gpu-probe-\(UUID().uuidString)/probe"))
    }

    func testTheMarkerRecordsASuccessfulGPUAttempt() throws {
        let marker = marker()
        let (_, outcome) = try DelegateSelection.create(.automatic, marker: marker) { delegate -> TrackerDelegate in
            XCTAssertEqual(marker.state, .attempting, "written before the risky call, so a crash leaves it behind")
            return delegate
        }
        XCTAssertEqual(outcome.active, .gpu); XCTAssertEqual(marker.state, .ok)
    }

    func testAnUnfinishedAttemptSendsTheNextLaunchStraightToTheCPU() throws {
        let marker = marker()
        marker.record(.attempting)
        var attempts: [TrackerDelegate] = []
        let (_, outcome) = try DelegateSelection.create(.automatic, marker: marker) { attempts.append($0); return $0 }
        XCTAssertEqual(attempts, [.cpu])
        XCTAssertEqual(outcome.fallbackReason, "the GPU delegate did not finish starting on an earlier launch")
    }

    func testAFailedAttemptIsRememberedAndExplicitGPUStillRetries() throws {
        let marker = marker()
        _ = try DelegateSelection.create(.automatic, marker: marker) { delegate -> TrackerDelegate in
            if delegate == .gpu { throw Unsupported() }
            return delegate
        }
        XCTAssertEqual(marker.state, .failed)
        var attempts: [TrackerDelegate] = []
        _ = try DelegateSelection.create(.automatic, marker: marker) { attempts.append($0); return $0 }
        XCTAssertEqual(attempts, [.cpu])
        _ = try DelegateSelection.create(.gpu, marker: marker) { attempts.append($0); return $0 }
        XCTAssertEqual(attempts, [.cpu, .gpu])
    }

    func testTheEnvironmentOverridesThePreference() {
        XCTAssertEqual(DelegatePreference.fromEnvironment([:]), .automatic)
        XCTAssertEqual(DelegatePreference.fromEnvironment(["TONYSTARK_TRACKER_DELEGATE": "CPU"]), .cpu)
        XCTAssertEqual(DelegatePreference.fromEnvironment(["TONYSTARK_TRACKER_DELEGATE": "gpu"]), .gpu)
        XCTAssertEqual(DelegatePreference.fromEnvironment(["TONYSTARK_TRACKER_DELEGATE": "nonsense"]), .automatic)
    }
}
