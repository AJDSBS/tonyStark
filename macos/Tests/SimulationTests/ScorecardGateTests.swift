import XCTest
import Gestures
import Intent
@testable import Simulation

/// The same gate CI enforces with tonystark-bench: the scorecard of the shipped smoothing settings
/// must stay inside Benchmarks/thresholds.json and must not be worse than Phase 0 where Phase 0 was good.
final class ScorecardGateTests: XCTestCase {
    private let benchmarks = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Benchmarks")

    private static let sharedCard = Bench.run(BenchConfiguration(mode: "smooth", seeds: 6, smoothing: .smooth(.standard)))
    private var card: Scorecard { Self.sharedCard }

    func testScorecardStaysInsideTheCommittedThresholds() throws {
        let thresholds = try Thresholds(contentsOf: benchmarks.appendingPathComponent("thresholds.json"))
        XCTAssertEqual(thresholds.violations(in: card), [])
    }

    func testEveryMetricIsMeasured() {
        for metric in ScorecardMetrics.all { XCTAssertNotNil(card.metrics[metric.key], metric.key) }
    }

    func testSmoothingBeatsPhase0OnLatencyJitterAndSettling() throws {
        let baseline = try Scorecard(contentsOf: benchmarks.appendingPathComponent("baseline-phase0.json"))
        XCTAssertEqual(baseline.mode, "phase0")
        for key in ["latency_p50_ms", "latency_p95_ms", "jitter_rms_px_mean", "jitter_rms_px_p95", "settle_ms_p50", "settle_ms_p95", "flick_lag_ms_p50"] {
            XCTAssertLessThan(card.metrics[key]!, baseline.metrics[key]!, key)
        }
    }

    func testGestureRecognitionIsNoWorseThanPhase0() throws {
        let baseline = try Scorecard(contentsOf: benchmarks.appendingPathComponent("baseline-phase0.json"))
        XCTAssertLessThanOrEqual(card.metrics["missed_gesture_rate"]!, baseline.metrics["missed_gesture_rate"]! + 1e-9)
        XCTAssertLessThanOrEqual(card.metrics["spurious_command_rate"]!, baseline.metrics["spurious_command_rate"]! + 1e-9)
        XCTAssertEqual(card.metrics["misfire_stream_rate"], 0)
        XCTAssertEqual(card.scenarios.map { $0.exact }, baseline.scenarios.map { $0.exact }, "the same runs match their expected commands")
    }

    func testPhase0BaselineHasTheSameShapeAsTheCurrentScorecard() throws {
        let baseline = try Scorecard(contentsOf: benchmarks.appendingPathComponent("baseline-phase0.json"))
        XCTAssertEqual(baseline.profiles, card.profiles)
        XCTAssertEqual(baseline.scenarios.map(\.name), card.scenarios.map(\.name))
        XCTAssertEqual(baseline.runs, card.runs)
    }
}
