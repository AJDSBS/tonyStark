import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Plugins
import Settings
@testable import Voice

/// Plugins as the app wires them: a manifest in a folder, discovered by the composition's registry, allowed by the user, then on
/// the radial menu, in the voice grammar and behind the executor the engine uses.
final class ConfirmHelpPluginPluginTests: XCTestCase {
    private var plugin: ChpPlugin!

    override func setUpWithError() throws { plugin = try ChpPlugin() }

    private func wedges(_ room: ChpRoom) -> [RadialMenuItem] { room.rig.composition.radialMenuItems }

    func testAnAllowedPluginAddsItsWedgeAfterHelp() {
        let room = ChpRoom()
        XCTAssertEqual(wedges(room), RadialMenuItem.defaults + [.help], "no plugin yet")
        XCTAssertEqual(plugin.install(into: room.rig.composition), [ChpPlugin.pluginID])
        XCTAssertEqual(room.rig.composition.registry.rejections, [])
        let items = wedges(room)
        XCTAssertEqual(items.map(\.id), RadialMenuItem.defaults.map(\.id) + ["help", ChpPlugin.commandID])
        XCTAssertEqual(items.last, RadialMenuItem(id: ChpPlugin.commandID, title: ChpPlugin.title, symbol: "lightbulb", action: .plugin(ChpPlugin.commandID)))
        XCTAssertEqual(room.rig.engine.radialMenuItems, items, "the engine reads the same wedges from its context")
    }

    func testAPluginThatIsNotAllowedYetIsNeitherOnTheMenuNorInTheGrammar() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition, allow: false)
        XCTAssertEqual(wedges(room), RadialMenuItem.defaults + [.help])
        XCTAssertEqual(room.rig.composition.pluginGrammarRules.count, 0)
        XCTAssertEqual(room.rig.composition.executor.perform(.plugin(id: ChpPlugin.commandID, argument: nil)), .failed(PluginFailure.needsPermission([.notify]).message))
        XCTAssertTrue(plugin.effects.isEmpty)
    }

    func testChoosingThePluginWedgeWithTheHandRunsTheCommandThroughTheComposition() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        let count = wedges(room).count
        XCTAssertEqual(count, 8)
        room.openRadialMenu()
        guard let opened = room.rig.presenter.events.compactMap({ event -> [RadialMenuItem]? in
            if case .radialOpened(_, let items) = event { return items } else { return nil }
        }).first else { return XCTFail("the radial menu did not open") }
        XCTAssertEqual(opened, wedges(room))
        room.chooseWedge(count - 1, of: count)
        XCTAssertTrue(room.rig.presenter.events.contains(.radialConfirmed(count - 1)))
        XCTAssertTrue(plugin.waitForEffect(), "the plugin process never asked for its effect")
        XCTAssertEqual(plugin.effects, [PluginEffect(type: "notify", text: "lights")])
        XCTAssertFalse(room.rig.performed.contains { if case .plugin = $0 { return true } else { return false } },
                       "a plugin command goes to the plugin host, not to the command recorder")
    }

    func testRevokingThePermissionLeavesHelpAsTheLastWedgeAndStopsDispatch() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        room.rig.composition.registry.grants = PluginGrants()
        XCTAssertEqual(wedges(room), RadialMenuItem.defaults + [.help])
        room.openRadialMenu()
        room.chooseWedge(6, of: 7)
        XCTAssertTrue(room.rig.presenter.events.contains(.radialConfirmed(6)), "Help is still the last wedge")
        XCTAssertFalse(room.rig.helpShown.isEmpty)
        XCTAssertTrue(plugin.effects.isEmpty)
        XCTAssertEqual(room.rig.composition.executor.perform(.plugin(id: ChpPlugin.commandID, argument: nil)), .failed(PluginFailure.needsPermission([.notify]).message))
    }

    func testTheVoiceAdapterUsesTheSamePluginDispatchingExecutorAsTheHand() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        let adapter = room.rig.composition.voiceExecutor
        XCTAssertEqual(adapter.perform(.plugin(id: ChpPlugin.commandID, argument: nil)), .done)
        XCTAssertTrue(plugin.waitForEffect(), "the voice adapter bypassed the composition's plugin host")
        XCTAssertEqual(plugin.effects, [PluginEffect(type: "notify", text: "lights")])
        XCTAssertFalse(room.rig.performed.contains { if case .plugin = $0 { return true } else { return false } },
                       "the desktop command recorder must never see .plugin as an ordinary command")
    }

    func testThePluginPhraseRoutesToThePluginCommandAndIsRisky() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        let rules = room.rig.composition.pluginGrammarRules
        XCTAssertEqual(rules.map(\.id), ["plugin:" + ChpPlugin.commandID])
        let grammar = CommandGrammar(extraRules: rules)
        guard case .command(.fixed(let command), _, _) = grammar.route(ChpPlugin.phrase) else { return XCTFail("\(grammar.route(ChpPlugin.phrase))") }
        XCTAssertEqual(command, .plugin(id: ChpPlugin.commandID, argument: nil))
        XCTAssertEqual(RiskTable.tier(of: command), .risky)
        guard case .unrecognized = CommandGrammar().route(ChpPlugin.phrase) else { return XCTFail("the built-in grammar knows the phrase") }
    }

    func testSayingThePluginPhraseWaitsForTheConfirmGestureAndThenRuns() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        room.voice.pipeline.grammar = CommandGrammar(extraRules: room.rig.composition.pluginGrammarRules)
        room.say("jarvis " + ChpPlugin.phrase, after: 1)
        guard case .confirming(.plugin(let id, nil), _) = room.voice.pipeline.state else { return XCTFail("not confirming: \(room.voice.pipeline.state)") }
        XCTAssertEqual(id, ChpPlugin.commandID)
        XCTAssertEqual(room.performed, [], "a plugin command never runs on the voice alone")
        XCTAssertTrue(room.rig.engine.isAwaitingConfirmation)
        room.hold(.palm, 1.2)
        room.idle(0.3)
        XCTAssertEqual(room.performed, [.plugin(id: ChpPlugin.commandID, argument: nil)])
        XCTAssertEqual(room.rig.confirmationEnds, [true])
    }

    func testAFistDeclinesThePluginPhrase() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        room.voice.pipeline.grammar = CommandGrammar(extraRules: room.rig.composition.pluginGrammarRules)
        room.say("jarvis " + ChpPlugin.phrase, after: 1)
        room.hold(.fist, 1)
        room.idle(0.3)
        XCTAssertEqual(room.performed, [])
        XCTAssertEqual(room.voice.rejections.last, .declined)
    }

    func testRevokingThePermissionRemovesTheWedgeAndThePhrase() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition)
        XCTAssertEqual(room.rig.composition.pluginGrammarRules.count, 1)
        room.rig.composition.registry.grants = PluginGrants()
        XCTAssertEqual(wedges(room), RadialMenuItem.defaults + [.help])
        XCTAssertEqual(room.rig.composition.pluginGrammarRules.count, 0)
        room.voice.pipeline.grammar = CommandGrammar(extraRules: room.rig.composition.pluginGrammarRules)
        room.say("jarvis " + ChpPlugin.phrase, after: 1)
        XCTAssertFalse(room.pending)
        XCTAssertEqual(room.voice.rejections.last, .unrecognized)
        XCTAssertEqual(room.performed, [])
        XCTAssertEqual(room.confirmation.requests, 0)
    }

    func testAllowingThePermissionAgainBringsBackTheWedgeAndThePhrase() {
        let room = ChpRoom()
        _ = plugin.install(into: room.rig.composition, allow: false)
        XCTAssertEqual(room.rig.composition.pluginGrammarRules.count, 0)
        room.rig.composition.registry.grants = PluginGrants(allowed: [ChpPlugin.pluginID: [.notify]])
        XCTAssertEqual(wedges(room).last?.id, ChpPlugin.commandID)
        XCTAssertEqual(room.rig.composition.pluginGrammarRules.count, 1)
    }
}
