import XCTest
import Gestures
import Intent
import Perception

final class ConfirmationEngineTests: XCTestCase {
    private func engine() -> ReplayEngine { ReplayEngine(session: .standard(cameraID: "cam")) }

    private func play(_ replay: ReplayEngine, _ script: inout SyntheticRecording, seconds: Double, _ hand: @escaping (Double) -> [TrackedHand]) {
        let first = script.frames.count
        script.hold(seconds, hand)
        for frame in script.frames[first...] { replay.process(frame, wall: frame.time) }
    }

    func testAnOpenPalmAnswersTheQuestionAndDoesNotAlsoClick() {
        let replay = engine()
        var script = SyntheticRecording(fps: 30)
        play(replay, &script, seconds: 2.4) { _ in [SyntheticHand.hand(.point, at: Point(0.5, 0.5))] }
        var answers: [(ConfirmAnswer, Double)] = []
        replay.engine.beginConfirmation(since: script.time) { answers.append(($0, $1)) }
        XCTAssertTrue(replay.engine.isAwaitingConfirmation)
        play(replay, &script, seconds: 0.4) { _ in [SyntheticHand.hand(.point, at: Point(0.5, 0.5))] }
        XCTAssertTrue(answers.isEmpty)
        play(replay, &script, seconds: 1.2) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.5))] }
        XCTAssertEqual(answers.map(\.0), [.confirmed])
        XCTAssertFalse(replay.engine.isAwaitingConfirmation)
        XCTAssertFalse(replay.commands.contains { if case .click = $0.command { return true } else { return false } }, "the palm that confirmed must not click")
        XCTAssertTrue(replay.hologramEvents.contains { $0.event == .confirmationAsked(prompt: "OPEN PALM TO CONFIRM · FIST TO CANCEL") })
        XCTAssertTrue(replay.hologramEvents.contains { $0.event == .confirmationEnded(confirmed: true) })
    }

    func testAFistDeclines() {
        let replay = engine()
        var script = SyntheticRecording(fps: 30)
        play(replay, &script, seconds: 0.5) { _ in [SyntheticHand.hand(.point, at: Point(0.5, 0.5))] }
        var answers: [ConfirmAnswer] = []
        replay.engine.beginConfirmation(since: script.time) { answer, _ in answers.append(answer) }
        play(replay, &script, seconds: 1) { _ in [SyntheticHand.hand(.fist, at: Point(0.5, 0.5))] }
        XCTAssertEqual(answers, [.declined])
    }

    func testTwoClapsWhileAskedDoNotOpenMissionControl() {
        let replay = engine()
        var script = SyntheticRecording(fps: 30)
        play(replay, &script, seconds: 0.3) { _ in [] }
        replay.engine.beginConfirmation(since: script.time) { _, _ in }
        for _ in 0..<2 {
            play(replay, &script, seconds: 0.25) { _ in [SyntheticHand.hand(.palm, at: Point(0.25, 0.5)), SyntheticHand.hand(.palm, at: Point(0.75, 0.5))] }
            play(replay, &script, seconds: 0.25) { _ in [SyntheticHand.hand(.palm, at: Point(0.47, 0.5)), SyntheticHand.hand(.palm, at: Point(0.53, 0.5))] }
        }
        XCTAssertFalse(replay.commands.contains { $0.command == .missionControl })
    }

    func testEndingTheWaitFromOutsideClearsItAndTellsTheHUD() {
        let replay = engine()
        replay.engine.beginConfirmation(since: 0) { _, _ in XCTFail("no answer was given") }
        replay.engine.endConfirmation()
        XCTAssertFalse(replay.engine.isAwaitingConfirmation)
        XCTAssertEqual(replay.hologramEvents.last?.event, .confirmationEnded(confirmed: nil))
    }

    func testAQuestionNobodyAnswersEndsByItself() {
        let replay = engine()
        var script = SyntheticRecording(fps: 30)
        replay.engine.beginConfirmation(since: 1, timeout: 2) { _, _ in XCTFail("no answer was given") }
        play(replay, &script, seconds: 4) { _ in [SyntheticHand.hand(.point, at: Point(0.5, 0.5))] }
        XCTAssertFalse(replay.engine.isAwaitingConfirmation)
    }
}
