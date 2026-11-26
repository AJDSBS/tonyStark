import XCTest
import Gestures
@testable import Simulation

/// A small slice of the universal-UX scorecard, enough to prove the machinery works; CI runs the whole population
/// against Benchmarks/universal-thresholds.json with tonystark-bench.
final class UniversalTests: XCTestCase {
    private let benchmarks = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Benchmarks")

    func testThePopulationSpansDisplaysLightHandsAndBodies() {
        let users = Population.standard()
        XCTAssertEqual(users.count, 32)
        XCTAssertEqual(Set(users.map(\.id)).count, 32)
        XCTAssertEqual(Set(users.map { $0.display.sizeClass }).count, 4)
        XCTAssertTrue(users.contains { $0.sensor.tremor != .none })
        XCTAssertTrue(users.contains { $0.sensor.lighting == .veryDim })
        XCTAssertTrue(users.contains { $0.accessibility.oneHanded })
        XCTAssertTrue(users.contains { $0.accessibility.dwellClick != nil })
    }

    func testThePopulationIsTheSameOnEveryCall() {
        XCTAssertEqual(Population.standard().map(\.id), Population.standard().map(\.id))
    }

    func testPeopleOnDifferentDisplaysAreAskedForDifferentTargets() {
        let users = Population.standard()
        let counts = Set(users.map { CalibrationPlan.make(for: $0.display).targets.count })
        XCTAssertGreaterThan(counts.count, 1)
    }

    func testAnOrdinaryUserFinishesSetupInUnderTwoMinutesWithAUsableMapping() throws {
        let user = try XCTUnwrap(Population.standard().first { $0.id.hasPrefix("u5-") })
        let outcome = OnboardingSimulation.run(user: user, seed: 1)
        XCTAssertTrue(outcome.completed, outcome.log.joined(separator: " | "))
        XCTAssertLessThan(outcome.seconds, 120)
        XCTAssertNotNil(outcome.calibration)
        XCTAssertEqual(outcome.captures.compactMap { $0 }.count, outcome.targets)
    }

    func testAUserInTheDarkIsToldAboutTheLightAndFinishesOnceTheyTurnOnALamp() throws {
        let user = try XCTUnwrap(Population.standard().first { $0.sensor.lighting == .veryDim })
        let outcome = OnboardingSimulation.run(user: user, seed: 1)
        XCTAssertTrue(outcome.completed, outcome.log.joined(separator: " | "))
        XCTAssertTrue(outcome.log.contains { $0.contains("lamp on") })
        XCTAssertGreaterThan(outcome.hints, 0)
    }

    func testTheUniversalScorecardMeasuresEveryMetricOnASmallPopulation() throws {
        let users = Array(Population.standard().prefix(4))
        let card = UniversalBench.run(UniversalConfiguration(users: users, seeds: 1, ambientHours: 0.05)) { _ in }
        for metric in ScorecardMetrics.universal where !["gesture_hit_rate_poor_light", "gesture_hit_rate_poor_light_off", "gesture_hit_rate_stiff", "gesture_hit_rate_stiff_default",
                                                   "tremor_jitter_ref_px_mean", "tremor_jitter_off_ref_px_mean", "tremor_latency_p95_ms", "one_handed_hit_rate", "dwell_click_hit_rate"].contains(metric.key) {
            XCTAssertNotNil(card.metrics[metric.key], metric.key)
        }
        XCTAssertEqual(card.metrics["setup_success_rate"], 1)
    }

    func testTheCommittedUniversalThresholdsNameOnlyRealMetrics() throws {
        let thresholds = try Thresholds(contentsOf: benchmarks.appendingPathComponent("universal-thresholds.json"))
        let known = Set(ScorecardMetrics.universal.map(\.key))
        for key in thresholds.metrics.keys { XCTAssertTrue(known.contains(key), key) }
    }
}
