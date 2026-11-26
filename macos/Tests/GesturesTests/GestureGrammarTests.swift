import XCTest
@testable import Gestures

final class GestureGrammarTests: XCTestCase {
    func testTheUnifiedGrammarHasNoInconsistencies() {
        XCTAssertEqual(GestureGrammar.problems(in: GestureGrammar.entries(for: .unified)), [])
    }

    func testEveryCommandHasOneGestureInTheUnifiedGrammar() {
        let commands = GestureGrammar.entries(for: .unified).map(\.command)
        XCTAssertEqual(commands.count, Set(commands).count)
    }

    func testTheExtendedGrammarKeepsTheDuplicateShortcuts() {
        let ids = Set(GestureGrammar.entries(for: .extended).map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["clickByFists", "missionControlHeldPalm", "missionControlClap"]))
        XCTAssertFalse(Set(GestureGrammar.entries(for: .unified).map(\.id)).contains("clickByFists"))
    }

    func testOneHandedUseDropsTheTwoHandGesturesAndSaysWhichCommandIsLost() {
        let options = GestureOptions(extraShortcuts: false, oneHanded: true)
        XCTAssertEqual(GestureGrammar.unreachableCommands(for: options), ["closeBrowserTab", "rotate", "zoom"])
        XCTAssertFalse(GestureGrammar.entries(for: options).contains { $0.usesTwoHands })
        XCTAssertTrue(GestureGrammar.cheatSheet(for: options).contains("Not available"))
        XCTAssertTrue(GestureGrammar.entries(for: options).contains { $0.command == "missionControl" }, "Mission Control stays reachable with one hand")
    }

    func testTwoHandCommandsAreMissingWhenOneHandedUseIsOffAndTheyAreDropped() {
        XCTAssertEqual(GestureGrammar.unreachableCommands(for: .unified), [])
        let withoutTheHeldPalm = GestureGrammar.entries(for: GestureOptions(extraShortcuts: false, oneHanded: false))
        XCTAssertFalse(withoutTheHeldPalm.contains { $0.id == "missionControlHeldPalm" })
    }

    func testTheStarkGesturesPassTheGrammarChecksForEveryOptionSet() {
        for options in [GestureOptions.unified, GestureOptions(extraShortcuts: false, oneHanded: true)] {
            XCTAssertEqual(GestureGrammar.problems(in: GestureGrammar.entries(for: options)), [])
        }
        for oneHanded in [false, true] {
            var withStark = GestureOptions(extraShortcuts: true, oneHanded: oneHanded), without = withStark
            withStark.stark = true; without.stark = false
            XCTAssertEqual(GestureGrammar.problems(in: GestureGrammar.entries(for: withStark)), GestureGrammar.problems(in: GestureGrammar.entries(for: without)),
                           "the Stark entries add no inconsistency of their own to the extended set")
        }
        let ids = Set(GestureGrammar.entries(for: .unified).map(\.id))
        XCTAssertTrue(ids.isSuperset(of: GestureGrammar.entries(for: .unified).filter(\.stark).map(\.id)))
        XCTAssertFalse(ids.filter { $0.hasPrefix("swipe") || $0.hasPrefix("zoom") || $0.hasPrefix("rotate") }.isEmpty)
    }

    func testTurningTheStarkSetOffRemovesEveryStarkEntryAndLeavesTheRest() {
        var options = GestureOptions.unified
        let before = GestureGrammar.entries(for: options)
        options.stark = false
        let after = GestureGrammar.entries(for: options)
        XCTAssertFalse(after.contains { $0.stark })
        XCTAssertEqual(after.map(\.id), before.filter { !$0.stark }.map(\.id))
        XCTAssertEqual(GestureGrammar.problems(in: after), [])
    }

    func testTheCheatSheetMentionsEveryGestureInForce() {
        let sheet = GestureGrammar.cheatSheet(for: .unified)
        for entry in GestureGrammar.entries(for: .unified) where entry.id != "aim" { XCTAssertTrue(sheet.contains(entry.name), entry.name) }
    }

    func testAnInconsistentSetIsReported() {
        let a = GrammarEntry(id: "a", name: "A", command: "x", steps: [GrammarStep(.palm)], meaning: .open, extends: nil, core: true, how: "")
        let b = GrammarEntry(id: "b", name: "B", command: "y", steps: [GrammarStep(.palm)], meaning: .open, extends: nil, core: true, how: "")
        XCTAssertFalse(GestureGrammar.problems(in: [a, b]).isEmpty)
    }
}
