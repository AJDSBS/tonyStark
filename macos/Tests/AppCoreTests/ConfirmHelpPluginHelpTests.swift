import XCTest
import AppCore
import Gestures
import Hologram
import Intent
import Perception
import Plugins
import Settings
import Spatial

/// The help panel: what the radial menu's Help wedge shows, what it says for this installation, and how the HUD's state draws it,
/// together with the confirmation prompt.
final class ConfirmHelpPluginHelpTests: XCTestCase {
    private var plugin: ChpPlugin!

    override func setUpWithError() throws { plugin = try ChpPlugin() }

    private func hud() -> HologramState {
        var state = HologramState()
        state.displays = [1: CGRect(x: 0, y: 0, width: 1470, height: 956)]
        state.mainDisplay = 1
        return state
    }

    func testTheHelpWedgeShowsTheCompositionsHelpLinesAndTheHUDDrawsThemThenFades() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        let count = room.rig.composition.radialMenuItems.count
        room.openRadialMenu()
        room.chooseWedge(6, of: count)
        XCTAssertEqual(room.rig.presenter.events.last { if case .radialConfirmed = $0 { return true } else { return false } }, .radialConfirmed(6))
        let lines = room.rig.composition.helpLines()
        XCTAssertEqual(room.rig.helpShown, [lines], "choosing Help emits helpShown with the composition's lines, once")
        XCTAssertFalse(room.rig.performed.contains { if case .plugin = $0 { return true } else { return false } }, "Help runs no plugin")
        XCTAssertFalse(room.rig.performed.contains(.missionControl))

        var state = hud()
        for event in room.rig.presenter.events { state.handle(event, at: 10) }
        let shown = state.scene(at: 11).texts.map(\.string)
        XCTAssertTrue(shown.contains("TONY STARK · WHAT YOU CAN DO"))
        for line in lines { XCTAssertTrue(shown.contains(line), "the panel lacks: \(line)") }
        XCTAssertFalse(state.scene(at: 10 + HologramState.helpDuration - 1).texts.isEmpty, "still up until the end of its time")
        XCTAssertTrue(state.scene(at: 10 + HologramState.helpDuration + 1).texts.isEmpty, "gone after \(HologramState.helpDuration) s")
        XCTAssertFalse(state.scene(at: 10 + HologramState.helpDuration + 2).texts.contains { $0.string == "TONY STARK · WHAT YOU CAN DO" })
    }

    func testPushingTheHelpPanelAwayDismissesIt() {
        var state = hud()
        state.handle(.helpShown(["one", "two"]), at: 0)
        XCTAssertEqual(state.scene(at: 1).texts.map(\.string), ["TONY STARK · WHAT YOU CAN DO", "one", "two"])
        state.handle(.dismissed, at: 2)
        XCTAssertFalse(state.scene(at: 2.1).texts.contains { $0.string == "one" })
        state.handle(.helpShown(["three"]), at: 3)
        state.handle(.helpHidden, at: 4)
        XCTAssertFalse(state.scene(at: 4.1).texts.contains { $0.string == "three" })
    }

    func testTheHelpTextMentionsAnAllowedPluginAndDropsItWhenRevoked() {
        let room = ChpRoom()
        let composition: AppComposition = room.rig.composition
        XCTAssertFalse(composition.helpLines().contains { $0.contains(ChpPlugin.title) })
        _ = plugin.install(into: composition)
        let allowed = composition.helpLines()
        XCTAssertTrue(allowed.contains("Plugins on the menu: \(ChpPlugin.title)"), "\(allowed)")
        XCTAssertTrue(allowed.contains { $0.hasPrefix("Radial menu wedges:") && $0.contains(ChpPlugin.title) && $0.contains("Mission Control") })
        XCTAssertTrue(allowed.contains { $0.hasPrefix("Help: choose Help on the radial menu") })
        XCTAssertFalse(allowed.contains { $0.hasPrefix("Radial menu wedges:") && $0.contains("Help") }, "the Help wedge is described on its own line, not listed among the wedges")
        composition.registry.grants = PluginGrants()
        XCTAssertFalse(composition.helpLines().contains { $0.contains(ChpPlugin.title) })
    }

    func testTheVoiceLineSaysHowToTurnVoiceOnWhenItIsOff() {
        let room = ChpRoom()
        let composition: AppComposition = room.rig.composition
        XCTAssertFalse(composition.voiceEnabled)
        let off = composition.helpLines()
        XCTAssertTrue(off.contains { $0.hasPrefix("Voice is off: Voice menu, Set up voice") }, "\(off)")
        XCTAssertFalse(off.contains { $0.hasPrefix("Voice: say") })
        composition.voiceEnabled = true
        let on = composition.helpLines()
        XCTAssertTrue(on.contains { $0.hasPrefix("Voice: say \"Jarvis") })
        XCTAssertTrue(on.contains { $0.hasPrefix("Risky commands ask first: open palm") && $0.contains("fist") })
        XCTAssertFalse(on.contains { $0.hasPrefix("Voice is off") })
        XCTAssertEqual(on.last, "Esc pauses control at any time")
    }

    func testTheHelpTextFollowsTheProfileAndThePointingMode() {
        let room = ChpRoom()
        let composition: AppComposition = room.rig.composition
        XCTAssertFalse(composition.helpLines().contains { $0.hasPrefix("Point along your line of sight") })
        var profile = room.rig.engine.profile
        profile.starkGestures = false
        room.rig.engine.profile = profile
        let plain = composition.helpLines()
        XCTAssertFalse(plain.contains { $0.hasPrefix("Radial menu wedges") }, "with the Stark gestures off there is no radial menu to describe")
        XCTAssertFalse(plain.contains { $0.hasPrefix("Help: choose Help") })
        profile.starkGestures = true
        room.rig.engine.profile = profile
        XCTAssertTrue(composition.helpLines().contains { $0.hasPrefix("Radial menu wedges") })
        let resolver = ChpSpatial.makeResolver()
        room.rig.engine.aimResolver = resolver
        XCTAssertTrue(composition.helpLines().contains { $0.hasPrefix("Point along your line of sight") })
        withExtendedLifetime(resolver) {}
    }

    func testTheConfirmationPromptShowsUntilAnsweredAndThenToastsTheAnswer() {
        let room = ChpRoom()
        room.say("jarvis close the tab", after: 1)
        room.hold(.palm, 1.2)
        let events = room.rig.presenter.events
        XCTAssertTrue(events.contains(.confirmationAsked(prompt: "OPEN PALM TO CONFIRM · FIST TO CANCEL")))
        var state = hud()
        for event in events {
            if case .confirmationEnded = event { break }
            state.handle(event, at: 0)
        }
        let asked = state.scene(at: 1).texts.map(\.string)
        XCTAssertTrue(asked.contains("OPEN PALM TO CONFIRM · FIST TO CANCEL"), "\(asked)")
        state.handle(.confirmationEnded(confirmed: true), at: 2)
        var after = state.scene(at: 2.3).texts.map(\.string)
        XCTAssertFalse(after.contains("OPEN PALM TO CONFIRM · FIST TO CANCEL"))
        XCTAssertTrue(after.contains("CONFIRMED"))
        after = state.scene(at: 2 + HologramState.toastDuration + 0.5).texts.map(\.string)
        XCTAssertFalse(after.contains("CONFIRMED"), "the toast fades")
    }

    func testAQuestionNobodyAnswersLeavesThePromptWhenItEndsWithNoAnswerAndAfterItsTimeWhenItNeverEnds() {
        var state = hud()
        state.handle(.confirmationAsked(prompt: "ASK"), at: 0)
        XCTAssertTrue(state.scene(at: 5).texts.contains { $0.string == "ASK" })
        state.handle(.confirmationEnded(confirmed: nil), at: 6)
        XCTAssertTrue(state.scene(at: 6.2).isEmpty, "an answer from a key or a timeout shows no toast")
        state.handle(.confirmationAsked(prompt: "AGAIN"), at: 10)
        XCTAssertTrue(state.scene(at: 10 + HologramState.promptDuration - 1).texts.contains { $0.string == "AGAIN" })
        XCTAssertTrue(state.scene(at: 10 + HologramState.promptDuration + 1).isEmpty, "a prompt nobody ends still goes away")
    }
}
