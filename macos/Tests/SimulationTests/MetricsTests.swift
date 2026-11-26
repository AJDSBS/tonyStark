import XCTest
import Intent
import Perception
@testable import Simulation

/// A cursor that follows a function of time, to check the metrics against a known answer.
private final class FunctionCursor: CursorRenderer {
    let position: (Double) -> CGPoint?
    init(_ position: @escaping (Double) -> CGPoint?) { self.position = position }
    func observe(_ command: TimedCommand) {}
    func position(at wall: Double) -> CGPoint? { position(wall) }
}

final class MetricsTests: XCTestCase {
    private let profile = SensorProfile.ideal

    private func run(_ spec: ScenarioSpec, seed: UInt64 = 2, delay: Double = 0, jitter: Double = 0) -> RunResult {
        var random = SeededRandom(seed: seed).forked("scenario")
        let scenario = spec.make(profile, &random)
        let stream = StreamGenerator.generate(scenario, profile: profile, seed: seed)
        let truth = BenchRunner.run(scenario, profile: profile, seed: seed)
        var generator = SeededRandom(seed: 99)
        return BenchRunner.run(scenario, profile: profile, seed: seed) { _ in
            _ = truth
            return FunctionCursor { wall in
                guard let p = RunResult(scenario: scenario, profile: self.profile, seed: seed, session: BenchRunner.session(), stream: stream,
                                        commands: [], cursor: []).truthScreen(at: wall - stream.epoch - delay) else { return nil }
                return CGPoint(x: p.x + jitter * generator.gaussian(), y: p.y + jitter * generator.gaussian())
            }
        }
    }

    func testAPerfectCursorMeasuresZeroLagZeroJitterAndNoOvershoot() throws {
        XCTAssertEqual(try XCTUnwrap(Metrics.latencyMs(run(.sweepMedium))), 0, accuracy: 2)
        XCTAssertEqual(try XCTUnwrap(Metrics.jitterRMS(run(.hold))), 0, accuracy: 0.01)
        let flick = try XCTUnwrap(Metrics.flick(run(.flickRight)))
        XCTAssertEqual(flick.overshootPx, 0, accuracy: 0.5)
        XCTAssertEqual(flick.lagMs, 0, accuracy: 3)
    }

    func testADelayedCursorMeasuresItsDelay() throws {
        for delay in [0.02, 0.05, 0.1] {
            XCTAssertEqual(try XCTUnwrap(Metrics.latencyMs(run(.sweepMedium, delay: delay))), delay * 1000, accuracy: 3)
            XCTAssertEqual(try XCTUnwrap(Metrics.latencyMs(run(.circle, delay: delay))), delay * 1000, accuracy: 3)
        }
        XCTAssertEqual(try XCTUnwrap(Metrics.flick(run(.flickRight, delay: 0.06))).lagMs, 60, accuracy: 4)
    }

    func testJitterMeasuresRandomCursorNoise() throws {
        // Two independent axes of sigma 2 px have an RMS distance of 2 * sqrt(2).
        XCTAssertEqual(try XCTUnwrap(Metrics.jitterRMS(run(.hold, jitter: 2))), 2 * 2.0.squareRoot(), accuracy: 0.3)
    }

    func testOvershootAndSettleTimeAreMeasured() throws {
        let overshooting = run(.flickRight, delay: 0)
        var scenario = overshooting.scenario
        guard case .flick(_, let end, _)? = scenario.window else { return XCTFail("not a flick") }
        let stream = overshooting.stream
        let reference = overshooting
        let cursor = FunctionCursor { wall in
            guard let target = reference.truthScreen(at: wall - stream.epoch) else { return nil }
            let t = wall - stream.epoch - end
            guard t > 0, t < 0.3 else { return target }
            // Ring past the target by up to 40 px for 0.3 s.
            return CGPoint(x: target.x + 40 * sin(t / 0.3 * .pi * 2) * exp(-t / 0.15), y: target.y)
        }
        scenario.window = overshooting.scenario.window
        let result = BenchRunner.run(overshooting.scenario, profile: profile, seed: 2) { _ in cursor }
        let flick = try XCTUnwrap(Metrics.flick(result))
        XCTAssertGreaterThan(flick.overshootPx, 15)
        XCTAssertGreaterThan(flick.settleMs, 150)
        XCTAssertLessThan(flick.settleMs, 320)
    }

    func testClickErrorFindsTheClickAndReportsMisses() throws {
        let scenarioRun = BenchRunner.run(ScenarioSpec.clickTarget, profile: profile, seed: 4)
        let error = try XCTUnwrap(Metrics.clickErrorPx(scenarioRun))
        XCTAssertLessThan(try XCTUnwrap(error), 1, "a clean sensor clicks where the finger is")
        var noClick = scenarioRun
        noClick = RunResult(scenario: scenarioRun.scenario, profile: profile, seed: 4, session: scenarioRun.session,
                            stream: scenarioRun.stream, commands: [], cursor: [])
        let missed = try XCTUnwrap(Metrics.clickErrorPx(noClick))
        XCTAssertNil(missed)
    }

    func testScorecardCountsMissesAndMisfires() {
        var configuration = BenchConfiguration(seeds: 2, profiles: [.ideal], scenarios: [ScenarioSpec.palmClick, ScenarioSpec.fidget])
        let card = Bench.run(configuration)
        XCTAssertEqual(card.metrics["missed_gesture_rate"], 0)
        XCTAssertEqual(card.metrics["misfire_stream_rate"], 0)
        configuration.scenarios = [ScenarioSpec.wave]
        XCTAssertEqual(Bench.run(configuration).runs, 2)
    }

    func testThresholdsReportEveryViolation() {
        let card = Scorecard(mode: "t", seedsPerProfile: 1, profiles: [], display: "", runs: 1,
                             metrics: ["latency_p95_ms": 50, "click_hit_rate": 0.8, "jitter_rms_px_p95": 1], scenarios: [], failures: [])
        let thresholds = Thresholds(metrics: ["latency_p95_ms": .init(max: 40), "click_hit_rate": .init(min: 0.9),
                                              "jitter_rms_px_p95": .init(max: 1.5), "misfire_stream_rate": .init(max: 0)])
        let violations = thresholds.violations(in: card)
        XCTAssertEqual(violations.count, 3)
        XCTAssertTrue(violations.contains { $0.hasPrefix("latency_p95_ms") })
        XCTAssertTrue(violations.contains { $0.hasPrefix("click_hit_rate") })
        XCTAssertTrue(violations.contains { $0.hasPrefix("misfire_stream_rate: no value") })
    }

    func testScorecardRoundTripsThroughJSON() throws {
        let card = Bench.run(BenchConfiguration(seeds: 1, profiles: [.ideal], scenarios: [ScenarioSpec.hold]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scorecard-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try card.write(json: url)
        XCTAssertEqual(try Scorecard(contentsOf: url), card)
        XCTAssertTrue(ScorecardReport.markdown(card, baseline: card).contains("Still-hand cursor jitter"))
    }
}
