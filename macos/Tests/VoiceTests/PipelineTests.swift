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

    func testTerminalCommandsEndOnAShortPauseAndExtendableOnesWaitForMore() {
        let h = Harness()
        h.play(say("jarvis mute"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.mute)])
        XCTAssertLessThan(h.pipeline.timings.endOfSpeechToExecute[0], 0.4)
        XCTAssertEqual(CommandGrammar().completion("mute"), .terminal)
        XCTAssertEqual(CommandGrammar().completion("scroll down"), .extendable)
        XCTAssertEqual(CommandGrammar().completion("open"), .incomplete)
    }

    func testSpeechAfterTheSpeculativeFinalIsStillPartOfTheCommand() {
        let h = Harness()
        let first = SpokenClip(f0: h.owner, words: ["jarvis", "scroll", "down"], tail: 0)
        h.play(first + SpokenClip(f0: h.owner, words: ["a", "bit"], lead: 0.2), after: 1)
        guard case .command(let template, _, _) = CommandGrammar().route("scroll down a bit"), case .scrollAtPointer(let pixels) = template else {
            return XCTFail("grammar")
        }
        guard case .command(.scrollAtPointer(let plain), _, _) = CommandGrammar().route("scroll down") else { return XCTFail("grammar") }
        XCTAssertNotEqual(plain, pixels)
        XCTAssertEqual(h.executor.performed.count, 1)
        guard case .scroll(let done, _)? = h.executor.performed.first else { return XCTFail("\(h.executor.performed)") }
        XCTAssertEqual(done, pixels, "the 0.2 s pause after 'scroll down' restarted the transcript instead of acting on it")
    }

    func testAVoiceJustUnderTheThresholdIsAskedToRepeatOnce() {
        let h = Harness()
        h.pipeline.timeouts.repeatBand = 1e6
        h.play(say("jarvis mute", f0: 230), after: 1)
        XCTAssertEqual(h.rejections, [.askedToRepeat])
        XCTAssertTrue(h.speech.spoken.contains("Sorry, say that again?"))
        h.play(say("mute", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [], "the repeat is held to the same threshold")
        XCTAssertEqual(h.rejections, [.askedToRepeat, .denied(.notOwner)])
        let risky = Harness()
        risky.pipeline.timeouts.repeatBand = 1e6
        risky.play(say("jarvis close the window", f0: 230), after: 1)
        XCTAssertEqual(risky.rejections, [.denied(.notOwner)], "risky commands are never re-asked")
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

    func testAGuestSessionGrantedFromTheMenuIsCappedAndAllowsOnlyGuestCommands() {
        let h = Harness()
        let session = h.pipeline.startGuestSession(duration: 10 * 3600)
        XCTAssertEqual(session.expires - session.started, 4 * 3600, accuracy: 1, "capped at the policy's longest session")
        h.play(say("jarvis pause the music", f0: 230), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        h.play(say("jarvis close the tab", f0: 230), after: 1)
        XCTAssertEqual(h.rejections.last, .denied(.guestNotPermitted(.risky)))
        h.pipeline.endGuestSession()
        h.play(say("jarvis pause the music", f0: 230), after: 1)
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
        h.play(say("jarvis make this tab go away"), after: 1)
        XCTAssertEqual(llm.calls, ["make this tab go away"])
        XCTAssertEqual(h.executor.performed, [])
        guard case .confirming(.spoken(.closeTab), _) = h.pipeline.state else { return XCTFail("\(h.pipeline.state)") }

        let impostor = Harness()
        impostor.pipeline.llm = llm
        impostor.play(say("jarvis make this tab go away", f0: 230), after: 1)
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

    func testOwnerCanPauseAndResumeTheGestureSurfaceByVoice() {
        let h = Harness()
        var actions: [VoiceControlAction] = []
        h.pipeline.controlSurface = { action in actions.append(action); return .done }
        h.play(say("jarvis hands off"), after: 1)
        h.play(say("jarvis hands on"), after: 1)
        XCTAssertEqual(actions, [.pauseGestures, .resumeGestures])
        XCTAssertTrue(h.events.contains(.control(.pauseGestures, .done)))
        XCTAssertTrue(h.events.contains(.control(.resumeGestures, .done)))
        XCTAssertEqual(h.executor.performed, [], "control-surface requests are not computer commands")
    }

    func testGuestsCannotOperateTheGestureSurface() {
        let h = Harness()
        var actions: [VoiceControlAction] = []
        h.pipeline.controlSurface = { action in actions.append(action); return .done }
        h.pipeline.startGuestSession(duration: 600)
        h.play(say("jarvis hands off", f0: 230), after: 1)
        XCTAssertEqual(actions, [])
        XCTAssertEqual(h.rejections.last, .denied(.ownerOnly))
    }

    func testControlSurfacePresenceFailureKeepsTheRealReason() {
        let h = Harness()
        h.presence.present = false
        var actions: [VoiceControlAction] = []
        h.pipeline.controlSurface = { action in actions.append(action); return .done }
        h.play(say("jarvis show commands"), after: 1)
        XCTAssertEqual(actions, [])
        XCTAssertEqual(h.rejections.last, .denied(.noFace))
    }

    func testControlSurfaceRequestsFollowSafeCommandsWhenCameraIsOff() {
        let h = Harness(policy: PresencePolicy(mode: .voiceOnlyWhenCameraOff))
        h.camera = .unavailable
        var actions: [VoiceControlAction] = []
        h.pipeline.controlSurface = { action in actions.append(action); return .done }
        h.play(say("jarvis show commands"), after: 1)
        XCTAssertEqual(actions, [.showHelp])
        h.play(say("jarvis hands on"), after: 1)
        XCTAssertEqual(actions, [.showHelp], "re-arming a control input is not a safe camera-off command")
        XCTAssertEqual(h.rejections.last, .denied(.cameraUnavailable))
    }

    func testControlSurfaceFailureIsSpokenRatherThanClaimingSuccess() {
        let h = Harness()
        h.pipeline.controlSurface = { _ in .failed("Gesture control is not ready yet.") }
        h.play(say("jarvis hands on"), after: 1)
        XCTAssertEqual(h.speech.spoken.last, "Gesture control is not ready yet.")
    }

    func testVoiceStatusesUseTheSameHolographicEventSurfaceAsGestures() {
        let h = Harness()
        var events: [HologramEvent] = []
        h.pipeline.onHologram = { events.append($0) }
        h.play(say("jarvis pause the music"), after: 1)
        let statuses = events.compactMap { event -> String? in
            if case .voiceStatus(let text) = event { return text } else { return nil }
        }
        XCTAssertTrue(statuses.contains { $0.hasPrefix("JARVIS") }, "\(statuses)")
        XCTAssertTrue(statuses.contains { $0.hasPrefix("HEARD ·") }, "\(statuses)")
        XCTAssertEqual(statuses.last, "DONE")
    }

    func testSpokenDismissEmitsTheHolographicDismissalThatClosesHelp() {
        let h = Harness()
        var events: [HologramEvent] = []
        h.pipeline.onHologram = { events.append($0) }
        h.pipeline.controlSurface = { action in
            if action == .showHelp { events.append(.helpShown(["help"])) }
            return .done
        }
        h.play(say("jarvis show commands"), after: 1)
        h.play(say("jarvis dismiss"), after: 1)
        guard let help = events.firstIndex(of: .helpShown(["help"])), let dismissed = events.firstIndex(of: .dismissed) else {
            return XCTFail("missing help or dismissal: \(events)")
        }
        XCTAssertLessThan(help, dismissed)
    }

    func testSpokenSpaceSwitchUsesTheSameHolographicFeedbackAsTheGesture() {
        let h = Harness()
        var events: [HologramEvent] = []
        h.pipeline.onHologram = { events.append($0) }
        h.play(say("jarvis next space"), after: 1)
        XCTAssertTrue(events.contains(.spaceSwiped(.right)), "\(events)")
    }

    func testSharedCommandExecutorAdapterDelegatesVerbatim() {
        let recorder = CommandRecorder()
        let adapter = VoiceCommandExecutorAdapter(recorder)
        let command = Command.plugin(id: "com.test.plugin.command", argument: nil)
        XCTAssertEqual(adapter.perform(command), .done)
        XCTAssertEqual(recorder.commands.map(\.command), [command])
    }
}
