import XCTest
import Hologram
import Intent
import Simulation
@testable import StarkSimulation

/// The seam neither workstream could test alone: a simulated hand stream through the real engine, its hologram events
/// through the HUD's state and sound design. The simulated hands, not hand-written events, decide what the HUD sees.
final class EndToEndHologramTests: XCTestCase {
    private struct Outcome {
        var sceneWasEmptyAtStart = true
        var drewDuringGesture = false
        var sceneEmptyAfterwards = false
        var cues = 0
        var starkEvents: [String] = []
    }

    private func play(_ spec: StarkSpec) -> Outcome {
        let profile = SensorProfile.standard[3]
        let seed = BenchRunner.seed(scenario: spec.name, profile: profile.name, index: 0)
        var random = SeededRandom(seed: seed).forked("scenario")
        let item = spec.make(profile, &random)
        let run = StarkBench.play(item, profile: profile, seed: seed)

        var state = HologramState()
        var design = SoundDesign()
        for id in item.session.layout.ids { state.displays[id] = item.session.layout.bounds(of: id) }
        design.displays = state.displays
        if let first = item.session.layout.ids.first, let bounds = item.session.layout.bounds(of: first) { state.mainDisplay = first; design.desktop = bounds }
        var scheduler = CueScheduler()
        var outcome = Outcome()
        outcome.sceneWasEmptyAtStart = state.scene(at: 0).isEmpty
        var last = 0.0
        for entry in run.hologramEvents {
            state.handle(entry.event, at: entry.time)
            last = entry.time
            if !state.scene(at: entry.time).isEmpty { outcome.drewDuringGesture = true }
            if entry.event.isStarkOutcome { outcome.starkEvents.append(entry.event.name) }
            for request in design.requests(for: entry.event) {
                if case .play = scheduler.schedule(request, at: entry.time) { outcome.cues += 1 }
            }
        }
        outcome.sceneEmptyAfterwards = state.scene(at: last + 5).isEmpty
        return outcome
    }

    func testEveryStarkGestureIsDrawnHeardAndThenTheHUDGoesIdle() {
        for spec in StarkScenarios.positives {
            let outcome = play(spec)
            XCTAssertTrue(outcome.sceneWasEmptyAtStart, spec.name)
            XCTAssertFalse(outcome.starkEvents.isEmpty, "\(spec.name) produced no hologram event")
            XCTAssertTrue(outcome.drewDuringGesture, "\(spec.name) drew nothing")
            XCTAssertGreaterThan(outcome.cues, 0, "\(spec.name) made no sound")
            XCTAssertTrue(outcome.sceneEmptyAfterwards, "\(spec.name) left the HUD drawing, so the renderer could not pause")
        }
    }

    func testRadialMenuOpensIsDrawnForEveryWedgeScenarioAndTheHUDGoesIdle() {
        for spec in StarkScenarios.radials {
            let outcome = play(spec)
            XCTAssertTrue(outcome.starkEvents.contains("radialOpened"), spec.name)
            XCTAssertTrue(outcome.drewDuringGesture, spec.name)
            XCTAssertTrue(outcome.sceneEmptyAfterwards, spec.name)
        }
    }

    func testNearMissesProduceNoStarkHologramEvent() {
        for spec in StarkScenarios.negatives {
            let outcome = play(spec)
            XCTAssertEqual(outcome.starkEvents, [], spec.name)
        }
    }
}
