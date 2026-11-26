import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Settings
@testable import Voice

/// The confirm bridge between the voice pipeline and the hand, through `AppComposition` and `AppSession`: a risky spoken command
/// asks, the engine watches the hand for the answer, and every other way the question can end (a timeout, a replacement, a spoken
/// cancel, a key) ends the engine's wait too. Camera frames and audio share one clock.
final class ConfirmHelpPluginConfirmTests: XCTestCase {
    private func ask(_ room: ChpRoom, _ words: String = "jarvis close the tab", file: StaticString = #filePath, line: UInt = #line) {
        room.say(words, after: 1)
        XCTAssertTrue(room.pending, "not confirming: \(room.voice.pipeline.state)", file: file, line: line)
        XCTAssertTrue(room.confirmation.isWaiting, file: file, line: line)
        XCTAssertTrue(room.rig.engine.isAwaitingConfirmation, "the engine should watch the hand for the answer", file: file, line: line)
    }

    func testAQuestionNobodyAnswersTimesOutAndTheEngineAndHUDLetGo() {
        let room = ChpRoom()
        ask(room)
        XCTAssertEqual(room.rig.confirmationsAsked, 1)
        XCTAssertEqual(room.rig.confirmationEnds, [])
        room.hold(nil, 8)
        XCTAssertEqual(room.voice.rejections.last, .confirmationTimedOut)
        XCTAssertFalse(room.confirmation.isWaiting)
        XCTAssertFalse(room.rig.engine.isAwaitingConfirmation, "the engine's wait must end when the question times out")
        XCTAssertEqual(room.rig.confirmationEnds, [nil], "the HUD is told the question went away without an answer")
        XCTAssertEqual(room.performed, [])
        room.hold(.palm, 1.5)
        XCTAssertEqual(room.performed, [], "a palm after the timeout answers nothing")
        XCTAssertEqual(room.rig.confirmationEnds, [nil])
    }

    func testASecondRiskyCommandReplacesThePendingOneAndRestartsTheWait() {
        let room = ChpRoom()
        ask(room, "jarvis close the tab")
        XCTAssertEqual(room.confirmation.requests, 1)
        ask(room, "jarvis quit spotify")
        guard case .confirming(.spoken(.quitApp), _) = room.voice.pipeline.state else { return XCTFail("not waiting on the new command: \(room.voice.pipeline.state)") }
        XCTAssertEqual(room.confirmation.requests, 2)
        XCTAssertEqual(room.rig.confirmationsAsked, 2, "the engine started a new wait for the new question")
        XCTAssertEqual(room.rig.confirmationEnds, [nil], "the old wait ended without an answer when the first question was replaced")
        XCTAssertEqual(room.voice.rejections.last, .cancelled)
        room.hold(.palm, 1.2)
        room.idle(0.3)
        XCTAssertEqual(room.performed.count, 1)
        guard case .spoken(.quitApp)? = room.performed.first else { return XCTFail("the replaced command ran: \(room.performed)") }
        XCTAssertEqual(room.rig.confirmationEnds, [nil, true])
    }

    func testSayingCancelEndsTheEngineWait() {
        let room = ChpRoom()
        ask(room)
        room.say("cancel", after: 1)
        XCTAssertEqual(room.voice.rejections.last, .cancelled)
        XCTAssertFalse(room.confirmation.isWaiting)
        XCTAssertFalse(room.rig.engine.isAwaitingConfirmation)
        XCTAssertEqual(room.rig.confirmationEnds, [nil])
        room.hold(.palm, 1.5)
        XCTAssertEqual(room.performed, [], "the palm after a spoken cancel confirms nothing")
    }

    func testReturnConfirmsAndEscDeclinesAndTheLatePalmDoesNothing() {
        let room = ChpRoom()
        ask(room)
        room.confirmation.respond(.confirmed, at: room.now)
        room.idle(0.3)
        XCTAssertEqual(room.performed, [.spoken(.closeTab)])
        XCTAssertFalse(room.rig.engine.isAwaitingConfirmation, "the next frame after the key ends the engine's wait")
        XCTAssertEqual(room.rig.confirmationEnds, [nil])
        room.hold(.palm, 1.5)
        XCTAssertEqual(room.performed, [.spoken(.closeTab)], "the palm that comes late must not run the command again")
        XCTAssertEqual(room.rig.confirmationEnds, [nil], "and the engine reports no answer from it")

        room.hold(nil, 0.5)
        ask(room, "jarvis quit spotify")
        room.confirmation.respond(.declined, at: room.now)
        room.idle(0.3)
        XCTAssertEqual(room.voice.rejections.last, .declined)
        XCTAssertEqual(room.performed, [.spoken(.closeTab)])
        XCTAssertFalse(room.rig.engine.isAwaitingConfirmation)
        XCTAssertEqual(room.rig.confirmationEnds, [nil, nil])
        room.hold(.fist, 1)
        XCTAssertEqual(room.rig.confirmationEnds, [nil, nil], "a fist after Esc answers nothing")
    }

    func testAPalmHeldBeforeTheQuestionHasToBeLoweredFirst() {
        let room = ChpRoom()
        room.hold(.palm, 1)
        room.pose = .palm
        ask(room)
        room.hold(.palm, 2)
        XCTAssertTrue(room.pending, "the palm that was already open answers nothing")
        XCTAssertEqual(room.performed, [])
        room.hold(nil, 0.4)
        XCTAssertTrue(room.pending)
        room.hold(.palm, 1.2)
        room.idle(0.3)
        XCTAssertEqual(room.performed, [.spoken(.closeTab)])
        XCTAssertEqual(room.rig.confirmationEnds, [true])
    }

    func testAFistHeldBeforeTheQuestionHasToBeLoweredFirstToo() {
        let room = ChpRoom()
        room.hold(.fist, 1)
        ask(room)
        room.hold(.fist, 1.5)
        XCTAssertTrue(room.pending)
        room.hold(nil, 0.4)
        room.hold(.fist, 1)
        room.idle(0.3)
        XCTAssertEqual(room.voice.rejections.last, .declined)
        XCTAssertEqual(room.performed, [])
        XCTAssertEqual(room.rig.confirmationEnds, [false])
    }

    func testAGuestSessionCannotRunRiskyCommandsSoNoWaitStarts() {
        let room = ChpRoom()
        room.voice.pipeline.startGuestSession(duration: 600)
        room.say("jarvis close the tab", after: 1, pitch: 220)
        XCTAssertEqual(room.voice.rejections.last, .denied(.guestNotPermitted(.risky)))
        XCTAssertFalse(room.pending)
        XCTAssertEqual(room.confirmation.requests, 0)
        XCTAssertFalse(room.rig.engine.isAwaitingConfirmation)
        room.hold(.palm, 1.5)
        XCTAssertEqual(room.performed, [])
        XCTAssertEqual(room.rig.confirmationsAsked, 0)
        XCTAssertEqual(room.rig.confirmationEnds, [])
    }

    func testAGuestMaySayASafeCommandWithoutAnyConfirmation() {
        let room = ChpRoom()
        room.voice.pipeline.startGuestSession(duration: 600)
        room.say("jarvis pause the music", after: 1, pitch: 220)
        XCTAssertEqual(room.performed, [.spoken(.playPause)])
        XCTAssertEqual(room.confirmation.requests, 0)
        XCTAssertEqual(room.rig.confirmationsAsked, 0)
    }

    /// Plays an open palm from the moment the question is asked and returns how long the hand had to hold it, in seconds.
    private func palmHold(profile: InteractionProfile) -> Double? {
        let rig = Rig()
        rig.installIdentityRoute()
        rig.engine.profile = profile
        var answered: (ConfirmAnswer, Double)?
        var time = 1000.0
        func feed(_ pose: Pose?, _ seconds: Double) {
            let end = time + seconds
            while time < end - 1e-9 {
                rig.feed(HandFrame(source: "sim", time: time, aspectRatio: 1, hands: pose.map { [ChpHand.hand($0, at: Point(0.5, 0.5))] } ?? []))
                time += 1.0 / 30
            }
        }
        feed(nil, 0.5)
        rig.engine.beginConfirmation(since: time) { answered = ($0, $1) }
        let started = time
        feed(.palm, 3)
        guard let (answer, at) = answered, answer == .confirmed else { return nil }
        return at - started
    }

    func testTheTimeScaleOfTheProfileLengthensTheHoldAndOneHandedDoesNot() throws {
        let normal = try XCTUnwrap(palmHold(profile: .legacy))
        var slow = InteractionProfile.legacy
        slow.accessibility.timeScale = 2
        let slowed = try XCTUnwrap(palmHold(profile: slow))
        var oneHanded = InteractionProfile.legacy
        oneHanded.accessibility.oneHanded = true
        let single = try XCTUnwrap(palmHold(profile: oneHanded))
        XCTAssertEqual(normal, 0.6, accuracy: 0.15)
        XCTAssertEqual(slowed, 1.2, accuracy: 0.15)
        XCTAssertGreaterThan(slowed, 1.8 * normal, "timeScale 2 doubles the hold")
        XCTAssertEqual(single, normal, accuracy: 0.05, "one-handed use changes which hand is read, not how long the hold is")
    }

    func testAnAccessibilityTimeScaleLengthensTheHoldOnTheFullVoicePath() {
        let slow = ChpRoom()
        var profile = InteractionProfile.legacy
        profile.accessibility.timeScale = 2
        slow.rig.engine.profile = profile
        ask(slow)
        slow.hold(.palm, 0.9)
        XCTAssertTrue(slow.pending, "0.9 s of palm is not yet a confirmation at timeScale 2")
        slow.hold(.palm, 0.9)
        slow.idle(0.3)
        XCTAssertEqual(slow.performed, [.spoken(.closeTab)])

        let normal = ChpRoom()
        ask(normal)
        normal.hold(.palm, 0.9)
        normal.idle(0.3)
        XCTAssertEqual(normal.performed, [.spoken(.closeTab)], "the default hold is under a second")
    }
}
