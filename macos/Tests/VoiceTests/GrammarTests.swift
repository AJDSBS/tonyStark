import XCTest
import Intent
@testable import Voice

final class GrammarTests: XCTestCase {
    let grammar = CommandGrammar()

    private func command(_ text: String) -> Command? {
        guard case .command(.fixed(let command), _, _) = grammar.route(text) else { return nil }
        return command
    }

    func testCommonPhrasingsRouteToTheirCommands() {
        XCTAssertEqual(command("pause the music"), .spoken(.playPause))
        XCTAssertEqual(command("um, next song please"), .spoken(.nextTrack))
        XCTAssertEqual(command("close the tab"), .spoken(.closeTab))
        XCTAssertEqual(command("open safari"), .spoken(.openApp("Safari")))
        XCTAssertEqual(command("switch to visual studio code"), .spoken(.switchToApp("Visual Studio Code")))
        XCTAssertEqual(command("turn the volume up three"), .spoken(.volumeUp(steps: 3)))
        XCTAssertEqual(command("undo that"), .spoken(.undo))
    }

    func testGestureSurfaceCommandsRouteToTheSharedCommandVocabulary() {
        XCTAssertEqual(command("dismiss"), .dismiss)
        XCTAssertEqual(command("next space"), .switchSpace(.right))
        XCTAssertEqual(command("previous space"), .switchSpace(.left))
        guard case .command(.zoomAtPointer(let zoom), _, _) = grammar.route("zoom in") else { return XCTFail("zoom in") }
        XCTAssertGreaterThan(zoom, 1)
        guard case .command(.rotateAtPointer(let radians), _, _) = grammar.route("rotate left") else { return XCTFail("rotate left") }
        XCTAssertGreaterThan(radians, 0)
        if case .command = grammar.route("zoom in on this") {
            XCTFail("zoom shortcuts act on the focused app; they are not deictic window commands")
        }
    }

    func testVoiceCanControlTheGestureSurfaceOnlyAsMetaRequests() {
        XCTAssertEqual(grammar.route("hands off"), .meta(.pauseGestures, confidence: 1))
        XCTAssertEqual(grammar.route("hands on"), .meta(.resumeGestures, confidence: 1))
        XCTAssertEqual(grammar.route("show commands"), .meta(.showHelp, confidence: 1))
        XCTAssertNil(command("pause gestures"), "these never execute as ordinary computer commands")
    }

    func testDeicticWordsBecomePointerTemplates() {
        guard case .command(.closeWindowAtPointer(let word), _, _) = grammar.route("close this window") else {
            return XCTFail("\(grammar.route("close this window"))")
        }
        XCTAssertEqual(word, 1)
        guard case .command(.moveWindow(let from, let to), _, _) = grammar.route("move this over there") else {
            return XCTFail("\(grammar.route("move this over there"))")
        }
        XCTAssertEqual([from, to], [1, 3])
    }

    func testConversationIsNotACommand() {
        for text in ["I think we should close the deal", "the music was great last night", "can you believe it", "open the door for me please mom"] {
            if case .command = grammar.route(text) { XCTFail(text) }
        }
    }

    func testMetaRequests() {
        XCTAssertEqual(grammar.route("cancel"), .meta(.cancel, confidence: 1))
        guard case .meta(.startGuestSession(let seconds), _) = grammar.route("start guest mode for ten minutes") else {
            return XCTFail("\(grammar.route("start guest mode for ten minutes"))")
        }
        XCTAssertEqual(seconds, 600)
    }

    func testCanExtendWaitsOnlyForUnfinishedPhrases() {
        XCTAssertTrue(grammar.canExtend("scroll down"))
        XCTAssertTrue(grammar.canExtend("open"))
        XCTAssertFalse(grammar.canExtend("pause the music"))
    }

    func testEveryCommandHasARiskTierAndRiskyOnesAreTheDestructiveOnes() {
        XCTAssertEqual(RiskTable.tier(of: .spoken(.playPause)), .safe)
        XCTAssertEqual(RiskTable.tier(of: .spoken(.openApp("Mail"))), .standard)
        for risky: SpokenCommand in [.closeWindow(at: nil), .closeTab, .quitApp(nil), .delete, .send] {
            XCTAssertEqual(RiskTable.tier(of: risky), .risky, "\(risky)")
        }
        XCTAssertEqual(RiskTable.tier(of: .closeBrowserTab), .risky)
    }
}

final class PointingTests: XCTestCase {
    func testWordResolvesToWhereThePointerRested() {
        let history = PointingHistory()
        for i in 0..<100 {
            let t = Double(i) / 60
            history.record(t < 0.8 ? CGPoint(x: 100, y: 100) : CGPoint(x: 800, y: 500), at: t)
        }
        let resolver = DeicticResolver()
        let early = resolver.point(for: TranscriptWord(text: "this", start: 0.3, end: 0.45), in: history)
        XCTAssertEqual(early?.x ?? 0, 100, accuracy: 1)
        let late = resolver.point(for: TranscriptWord(text: "there", start: 1.3, end: 1.45), in: history)
        XCTAssertEqual(late?.x ?? 0, 800, accuracy: 1)
    }

    func testHandDrivenCursorWinsOverTheMouseForVoicePointing() {
        let history = PointingHistory()
        for i in 0..<100 {
            let t = Double(i) / 60
            history.record(CGPoint(x: 900, y: 700), at: t)
            history.recordHand(CGPoint(x: 100, y: 100), at: t)
        }
        let point = DeicticResolver().point(for: TranscriptWord(text: "this", start: 0.3, end: 0.45), in: history)
        XCTAssertEqual(point?.x ?? 0, 100, accuracy: 1)
        XCTAssertEqual(point?.y ?? 0, 100, accuracy: 1)
    }

    func testMouseRemainsTheFallbackWhenNoHandIsAiming() {
        let history = PointingHistory()
        for i in 0..<100 { history.record(CGPoint(x: 900, y: 700), at: Double(i) / 60) }
        let point = DeicticResolver().point(for: TranscriptWord(text: "this", start: 0.3, end: 0.45), in: history)
        XCTAssertEqual(point?.x ?? 0, 900, accuracy: 1)
    }

    func testMouseTakesBackOverAfterTheHandStopsAndTheMouseIsElsewhere() {
        let history = PointingHistory()
        for i in 0..<30 {
            let t = Double(i) / 60
            history.recordHand(CGPoint(x: 100, y: 100), at: t)
            history.record(CGPoint(x: 900, y: 700), at: t)
        }
        for i in 30..<45 { history.record(CGPoint(x: 900, y: 700), at: Double(i) / 60) }

        let whileHandIsCurrent = history.samples(from: 0.45, to: 0.58)
        XCTAssertTrue(whileHandIsCurrent.allSatisfy { $0.source == .hand })
        let afterTakeover = history.samples(from: 0.45, to: 0.7)
        XCTAssertFalse(afterTakeover.isEmpty)
        XCTAssertTrue(afterTakeover.allSatisfy { $0.source == .mouse })
        let point = DeicticResolver().point(for: TranscriptWord(text: "this", start: 0.5, end: 0.62), in: history)
        XCTAssertEqual(point?.x ?? 0, 900, accuracy: 1)
        XCTAssertEqual(point?.y ?? 0, 700, accuracy: 1)
    }

    func testMovingPointerOrNoSamplesLeavesTheWordUnresolved() {
        let history = PointingHistory()
        for i in 0..<120 { history.record(CGPoint(x: Double(i) * 30, y: 0), at: Double(i) / 60) }
        let word = TranscriptWord(text: "this", start: 0.8, end: 0.9)
        XCTAssertNil(DeicticResolver().point(for: word, in: history))
        XCTAssertNil(DeicticResolver().resolve(.closeWindowAtPointer(word: 0), words: [word], context: nil, end: 1))
        XCTAssertNil(DeicticResolver().resolve(.closeWindowAtPointer(word: 0), words: [word], context: PointingHistory(), end: 1))
    }

    func testMoveNeedsTwoDistinctPlaces() {
        let history = PointingHistory()
        for i in 0..<180 { history.record(CGPoint(x: 400, y: 300), at: Double(i) / 60) }
        let words = [TranscriptWord(text: "move", start: 0.2, end: 0.4), TranscriptWord(text: "this", start: 0.5, end: 0.7),
                     TranscriptWord(text: "over", start: 1.5, end: 1.7), TranscriptWord(text: "there", start: 1.8, end: 2.0)]
        XCTAssertNil(DeicticResolver().resolve(.moveWindow(fromWord: 1, toWord: 3), words: words, context: history, end: 2.1))
    }
}
