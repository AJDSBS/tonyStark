import XCTest
import Intent
import Perception
@testable import Voice
import VoiceSimulation

final class PipelineTests: XCTestCase {
    private func say(_ words: String, f0: Double = 120, gap: Double = 0.1) -> SpokenClip {
        SpokenClip(f0: f0, words: words.split(separator: " ").map(String.init), gapAfterFirst: gap)
    }

    func testOwnerSafeCommandRunsWithoutConfirmationAndRecordsLatency() {
        let h = Harness()
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        XCTAssertEqual(h.confirmationsRequested, 0)
        XCTAssertEqual(h.pipeline.timings.endOfSpeechToExecute.count, 1)
        XCTAssertLessThan(h.pipeline.timings.endOfSpeechToExecute[0], 0.8)
        XCTAssertEqual(h.pipeline.state, .idle)
    }

    func testRiskyCommandWaitsForTheConfirmGesture() {
        let h = Harness()
        h.play(say("jarvis close the tab"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        guard case .confirming(.spoken(.closeTab), _) = h.pipeline.state else { return XCTFail("not confirming: \(h.pipeline.state)") }
        XCTAssertTrue(h.confirmation.isWaiting)
        XCTAssertTrue(h.speech.spoken.last?.contains("Confirm with a gesture") ?? false)
        h.confirmation.respond(.confirmed, at: h.now)
        h.idle(0.1)
        XCTAssertEqual(h.executor.performed, [.spoken(.closeTab)])
    }

    func testDeclinedOrUnansweredConfirmationRunsNothing() {
        let declined = Harness()
        declined.play(say("jarvis quit spotify"), after: 1)
        declined.confirmation.respond(.declined, at: declined.now)
        declined.idle(0.2)
        XCTAssertEqual(declined.executor.performed, [])
        XCTAssertEqual(declined.rejections.last, .declined)

        let silent = Harness()
        silent.play(say("jarvis delete it"), after: 1)
        silent.idle(silent.pipeline.timeouts.confirmation + 0.5)
        XCTAssertEqual(silent.executor.performed, [])
        XCTAssertEqual(silent.rejections.last, .confirmationTimedOut)
        silent.confirmation.respond(.confirmed, at: silent.now)
        silent.idle(0.2)
        XCTAssertEqual(silent.executor.performed, [], "a late gesture must not revive a timed-out command")
    }

    func testSayingCancelDuringConfirmationCancels() {
        let h = Harness()
        h.play(say("jarvis close the window"), after: 1)
        guard case .confirming = h.pipeline.state else { return XCTFail("not confirming") }
        h.play(say("cancel"), after: 1)
        XCTAssertEqual(h.rejections.last, .cancelled)
        XCTAssertEqual(h.pipeline.state, .idle)
        h.confirmation.respond(.confirmed, at: h.now)
        h.idle(0.2)
        XCTAssertEqual(h.executor.performed, [])
    }

    func testNewWakeWordReplacesAPendingConfirmation() {
        let h = Harness()
        h.play(say("jarvis close the window"), after: 1)
        h.play(say("jarvis next song"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.nextTrack)])
    }

    func testImpostorIsRejectedSilently() {
        let h = Harness()
        h.play(say("jarvis pause the music", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        XCTAssertEqual(h.rejections.last, .denied(.notOwner))
        XCTAssertTrue(h.speech.spoken.isEmpty)
    }

    func testOwnerWithoutFaceOrCameraIsRejectedUnderStrictPolicy() {
        let noFace = Harness()
        noFace.presence.present = false
        noFace.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(noFace.executor.performed, [])
        XCTAssertEqual(noFace.rejections.last, .denied(.noFace))

        let off = Harness()
        off.camera = .unavailable
        off.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(off.executor.performed, [])
        XCTAssertEqual(off.rejections.last, .denied(.cameraUnavailable))
    }

    func testCameraOffAllowsOnlySafeCommandsWhenTheOwnerOptsIn() {
        let h = Harness(policy: PresencePolicy(mode: .voiceOnlyWhenCameraOff))
        h.camera = .unavailable
        h.play(say("jarvis pause the music"), after: 1)
        h.play(say("jarvis open safari"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        XCTAssertEqual(h.rejections.last, .denied(.cameraUnavailable))
    }

    func testWakeWordAloneThenCommandInTheNextUtterance() {
        let h = Harness()
        h.play(say("jarvis"), after: 0.5)
        guard case .awake = h.pipeline.state else { return XCTFail("not awake: \(h.pipeline.state)") }
        h.play(say("mute"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.mute)])
    }

    func testAwakeTimesOutAndSpeechWithoutWakeWordDoesNothing() {
        let h = Harness()
        h.play(say("jarvis"), after: h.pipeline.timeouts.awake + 1)
        XCTAssertEqual(h.pipeline.state, .idle)
        h.play(say("pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
    }

    func testOwnSpeechIsIgnoredWhileSpeaking() {
        let h = Harness(finishSpeaking: false)
        h.pipeline.timeouts.confirmation = 30
        h.play(say("jarvis close the window"), after: 1)
        XCTAssertTrue(h.pipeline.isSpeaking)
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [], "audio heard while the prompt plays must be ignored")
        h.speech.finishSpeaking()
        h.idle(0.5)
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)], "\(h.events.suffix(12))")
    }

    func testGuestSessionAllowsSafeCommandsUntilItExpires() {
        let h = Harness()
        h.play(say("jarvis pause the music", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        h.play(say("jarvis start guest mode for ten minutes"), after: 1)
        guard let session = h.pipeline.guestSession else { return XCTFail("no guest session") }
        XCTAssertEqual(session.expires - session.started, 600, accuracy: 1)
        h.play(say("jarvis pause the music", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        h.play(say("jarvis close the tab", f0: 230), after: 1)
        XCTAssertEqual(h.rejections.last, .denied(.guestNotPermitted(.risky)))
        h.play(say("jarvis start guest mode", f0: 230), after: 1)
        XCTAssertEqual(h.rejections.last, .denied(.ownerOnly), "a guest cannot extend the session")
        h.now += 601
        h.play(say("jarvis pause the music", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        XCTAssertEqual(h.rejections.last, .denied(.notOwner))
    }

    func testDeicticCommandUsesWhereThePointerRested() {
        let h = Harness()
        h.play(say("jarvis close this"), after: 1)
        guard case .confirming(.spoken(.closeWindow(let point)), _) = h.pipeline.state else { return XCTFail("\(h.pipeline.state)") }
        XCTAssertEqual(point, CGPoint(x: 400, y: 300))
    }

    func testLanguageModelProposalsStillNeedOwnerAndConfirmation() {
        let h = Harness()
        let llm = FakeLLM()
        llm.reply = ToolCall(name: "close_tab")
        h.pipeline.llm = llm
        h.play(say("jarvis get rid of this tab"), after: 1)
        XCTAssertEqual(llm.calls, ["get rid of this tab"])
        XCTAssertEqual(h.executor.performed, [])
        guard case .confirming(.spoken(.closeTab), _) = h.pipeline.state else { return XCTFail("\(h.pipeline.state)") }

        let impostor = Harness()
        impostor.pipeline.llm = llm
        impostor.play(say("jarvis get rid of this tab", f0: 230), after: 1)
        XCTAssertEqual(llm.calls.count, 1, "non-owners never reach the language model")
        XCTAssertEqual(impostor.executor.performed, [])
    }

    func testNothingRunsBeforeEnrollment() {
        let h = Harness(enrolled: false)
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        XCTAssertEqual(h.rejections.last, .denied(.noOwnerEnrolled))
    }

    func testAmbiguousRequestAsksInsteadOfGuessing() {
        let h = Harness()
        h.pipeline.grammar = CommandGrammar(appNames: ["Tab"])
        h.play(say("jarvis close tab"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        XCTAssertTrue(h.speech.spoken.last?.hasPrefix("Did you mean") ?? false, "\(h.speech.spoken)")
    }

    func testFailedCommandIsSpoken() {
        let h = Harness()
        h.executor.outcome = .failed("I couldn’t find an app called Foo.")
        h.play(say("jarvis open safari"), after: 1)
        XCTAssertEqual(h.speech.spoken.last, "I couldn’t find an app called Foo.")
    }
}
