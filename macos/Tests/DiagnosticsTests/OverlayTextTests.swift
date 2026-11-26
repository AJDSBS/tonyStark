import XCTest
@testable import Diagnostics

final class OverlayTextTests: XCTestCase {
    func testOverlayLinesShowFpsAndEveryStage() {
        let snapshot = LatencySnapshot(
            fps: 23.8, frames: 240, inference: Percentiles(p50: 0.0121, p95: 0.0203),
            gesture: Percentiles(p50: 0.0004, p95: 0.0011), queueing: Percentiles(p50: 0.002, p95: 0.006),
            motionToAction: Percentiles(p50: 0.0312, p95: 0.048), actionSamples: 57)
        XCTAssertEqual(snapshot.overlayLines, [
            "23.8 fps · 240 frames",
            "motion→action p50  31.2  p95  48.0 ms  n=57",
            "inference     p50  12.1  p95  20.3 ms",
            "queue         p50   2.0  p95   6.0 ms",
            "gesture       p50   0.4  p95   1.1 ms"
        ])
    }

    func testMissingStagesShowADash() {
        let snapshot = LatencySnapshot(fps: 0, frames: 0, inference: nil, gesture: nil, queueing: nil,
                                       motionToAction: nil, actionSamples: 0)
        XCTAssertEqual(snapshot.overlayLines[1], "motion→action –")
    }
}
