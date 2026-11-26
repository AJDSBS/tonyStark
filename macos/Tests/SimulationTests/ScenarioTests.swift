import XCTest
import Gestures
import Perception
@testable import Simulation

final class ScenarioTests: XCTestCase {
    func testEveryPositiveScenarioProducesExactlyItsCommandsOnAPerfectSensor() {
        for spec in ScenarioSpec.positives {
            for seed in 1...3 as ClosedRange<UInt64> {
                let run = BenchRunner.run(spec, profile: .ideal, seed: seed)
                XCTAssertEqual(run.observedKinds, run.scenario.expected, "\(spec.name) seed \(seed)")
            }
        }
    }

    func testNegativeScenariosProduceNoCommandsOnPerfectAndRealisticSensors() {
        for spec in ScenarioSpec.negatives {
            for profile in [SensorProfile.ideal] + SensorProfile.standard {
                for index in 0..<3 {
                    let run = BenchRunner.run(spec, profile: profile, seed: BenchRunner.seed(scenario: spec.name, profile: profile.name, index: index))
                    XCTAssertEqual(run.observedKinds, [], "\(spec.name) · \(profile.name) · \(index) misfired: \(BenchTrace.describe(run))")
                }
            }
        }
    }

    func testNegativeScenariosStayCommandFreeUnderNoisySensors() {
        for spec in ScenarioSpec.negatives {
            for profile in SensorProfile.standard {
                var noisy = profile; noisy.noise = .noisy
                let run = BenchRunner.run(spec, profile: noisy, seed: BenchRunner.seed(scenario: spec.name, profile: profile.name, index: 9))
                XCTAssertEqual(run.observedKinds, [], "\(spec.name) · \(profile.name) noisy")
            }
        }
    }

    func testNegativeScenariosNeverHoldAPointLongEnoughToArm() {
        for spec in ScenarioSpec.negatives {
            var random = SeededRandom(seed: 5)
            let scenario = spec.make(.ideal, &random)
            let stream = StreamGenerator.generate(scenario, profile: .ideal, seed: 5)
            var pointSince: Double?
            var longest = 0.0
            for delivered in stream.frames {
                let isPoint = delivered.frame.hands.count == 1 &&
                    SpatialHandGeometry(image: delivered.frame.hands[0].image, world: delivered.frame.hands[0].world).sample()?.pose == .point
                if isPoint { pointSince = pointSince ?? delivered.frame.time; longest = max(longest, delivered.frame.time - pointSince!) }
                else { pointSince = nil }
            }
            XCTAssertLessThan(longest, 0.6, "\(spec.name) holds a point for \(longest) s, which would be a real gesture")
        }
    }

    func testEveryScenarioIsLongEnoughForItsMetricWindow() {
        for spec in ScenarioSpec.positives {
            var random = SeededRandom(seed: 1)
            let scenario = spec.make(.ideal, &random)
            switch scenario.window {
            case .hold(_, let end)?: XCTAssertLessThan(end, scenario.duration)
            case .motion(_, let end)?: XCTAssertLessThan(end, scenario.duration)
            case .flick(_, _, let end)?: XCTAssertLessThan(end, scenario.duration)
            case .click(let at)?: XCTAssertLessThan(at, scenario.duration)
            case nil: break
            }
        }
    }
}
