import XCTest
import Simulation
@testable import StarkSimulation

/// The same gate CI enforces with tonystark-bench --suite stark, on a smaller run.
final class StarkScorecardTests: XCTestCase {
    private let benchmarks = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Benchmarks")

    private static let sharedCard = StarkBench.run(seeds: 2, ambientHours: 1) { _ in }

    func testScorecardStaysInsideTheCommittedThresholds() throws {
        var thresholds = try Thresholds(contentsOf: benchmarks.appendingPathComponent("thresholds-stark.json"))
        XCTAssertFalse(thresholds.metrics.isEmpty)
        // A debug build is several times slower than the release build CI times, and this run is shorter.
        thresholds.metrics["pipeline_frame_us_p99"] = nil
        thresholds.metrics["ambient_hours"] = nil
        XCTAssertEqual(Self.sharedCard.violations(thresholds), [])
    }

    func testEveryGestureAndDirectionHasPositiveRunsAndNoRunMadeAnExtraCommand() {
        let positives = Self.sharedCard.rows.filter { $0.kind == .positive }
        for name in ["zoomIn", "zoomOut", "rotateClockwise", "rotateCounterClockwise", "flickLeft", "flickRight", "toss", "palmPush", "swipeLeft", "swipeRight"] {
            XCTAssertTrue(positives.contains { $0.name == "stark.\(name)" && $0.runs > 0 }, name)
        }
        XCTAssertTrue(positives.contains { $0.gesture == "radialMenu" })
        XCTAssertEqual(positives.reduce(0) { $0 + $1.extra }, 0)
    }

    func testEveryGestureHasNearMissStreamsThatMakeNothingHappen() {
        let negatives = Self.sharedCard.rows.filter { $0.kind == .negative }
        XCTAssertGreaterThanOrEqual(negatives.count, 20)
        XCTAssertEqual(negatives.reduce(0) { $0 + $1.extra }, 0, "near misses that fired: \(negatives.filter { $0.extra > 0 }.map(\.name))")
    }
}
