import XCTest
@testable import Diagnostics

final class LatencyMonitorTests: XCTestCase {
    private func timing(at t: Double, inference: Double = 0.01, gesture: Double = 0.002, queue: Double = 0.003,
                        action: Double? = nil) -> FrameTiming {
        var timing = FrameTiming(captured: t)
        timing.inferenceStarted = t
        timing.inferenceFinished = t + inference
        timing.gestureStarted = t + inference + queue
        timing.gestureFinished = t + inference + queue + gesture
        timing.actionDispatched = action.map { t + $0 }
        return timing
    }

    func testStageDurationsAreDerivedFromTimestamps() {
        let frame = timing(at: 10, inference: 0.02, gesture: 0.004, queue: 0.006, action: 0.03)
        XCTAssertEqual(frame.inference ?? -1, 0.02, accuracy: 1e-9)
        XCTAssertEqual(frame.queueing ?? -1, 0.006, accuracy: 1e-9)
        XCTAssertEqual(frame.gesture ?? -1, 0.004, accuracy: 1e-9)
        XCTAssertEqual(frame.motionToAction ?? -1, 0.03, accuracy: 1e-9)
        XCTAssertNil(FrameTiming(captured: 1).motionToAction)
    }

    func testFpsAndPercentilesOverTheWindow() {
        let monitor = LatencyMonitor(window: 10)
        // 21 frames at 20 fps; motion-to-action 1...20 ms on the first twenty.
        for i in 0..<21 {
            monitor.record(timing(at: 100 + Double(i) * 0.05, action: i < 20 ? Double(i + 1) / 1000 : nil))
        }
        let snapshot = monitor.snapshot()
        XCTAssertEqual(snapshot.frames, 21)
        XCTAssertEqual(snapshot.fps, 20, accuracy: 1e-6)
        XCTAssertEqual(snapshot.actionSamples, 20)
        XCTAssertEqual(snapshot.motionToAction?.p50 ?? -1, 0.010, accuracy: 1e-9)
        XCTAssertEqual(snapshot.motionToAction?.p95 ?? -1, 0.019, accuracy: 1e-9)
        XCTAssertEqual(snapshot.inference?.p50 ?? -1, 0.01, accuracy: 1e-9)
    }

    func testOldFramesLeaveTheWindow() {
        let monitor = LatencyMonitor(window: 2)
        monitor.record(timing(at: 0))
        monitor.record(timing(at: 1))
        monitor.record(timing(at: 5))
        XCTAssertEqual(monitor.snapshot().frames, 1)
        monitor.reset()
        XCTAssertEqual(monitor.snapshot().frames, 0)
        XCTAssertNil(monitor.snapshot().motionToAction)
    }

    func testPercentilesUseNearestRank() {
        XCTAssertEqual(LatencyMonitor.percentiles([4, 1, 3, 2]), Percentiles(p50: 2, p95: 4))
        XCTAssertEqual(LatencyMonitor.percentiles([7]), Percentiles(p50: 7, p95: 7))
        XCTAssertNil(LatencyMonitor.percentiles([]))
    }

    func testSummaryReportsMissingActionsAsADash() {
        let monitor = LatencyMonitor()
        monitor.record(timing(at: 1))
        monitor.record(timing(at: 1.05))
        XCTAssertTrue(monitor.snapshot().summary.contains("motion→action p50/p95 – ms (n=0)"))
    }

    func testTimingLogThrottlesAndWritesFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-\(UUID().uuidString)/timing.log")
        let log = TimingLog(interval: 5)
        log.setFile(url)
        let monitor = LatencyMonitor()
        monitor.record(timing(at: 1))
        XCTAssertTrue(log.report(monitor.snapshot(), at: 100))
        XCTAssertFalse(log.report(monitor.snapshot(), at: 102))
        XCTAssertTrue(log.report(monitor.snapshot(), at: 106))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
