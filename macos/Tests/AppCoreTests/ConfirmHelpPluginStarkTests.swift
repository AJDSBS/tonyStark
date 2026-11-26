import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Plugins
import Settings
import Spatial
import SpatialSimulation
@testable import Voice

/// The Stark gestures with the spatial resolver on the engine's aim path, as the app runs after `Where are your screens`. The
/// resolver is the real `SpatialAimResolver`; the face is never seen, so it aims with the fingertip fallback, which still takes
/// the engine's spatial branch (its own route, smoothing and hold) instead of the saved four-point mapping. No calibration route is
/// saved in these rooms, so nothing but the resolver can aim.
final class ConfirmHelpPluginStarkTests: XCTestCase {
    private var plugin: ChpPlugin!
    private var resolver: SpatialAimResolver!

    override func setUpWithError() throws {
        plugin = try ChpPlugin()
        resolver = ChpSpatial.makeResolver()
    }

    private func room() -> ChpRoom {
        let room = ChpRoom(identityRoute: false)
        room.rig.engine.aimResolver = resolver
        room.intrinsics = .assumed(width: 640, height: 480)
        return room
    }

    private func clap(_ room: ChpRoom, times: Int = 2) {
        for _ in 0..<times {
            room.extraHands = [ChpHand.hand(.palm, at: Point(0.75, 0.5))]
            room.hold(.palm, 0.25, at: Point(0.25, 0.5))
            room.extraHands = [ChpHand.hand(.palm, at: Point(0.53, 0.5))]
            room.hold(.palm, 0.25, at: Point(0.47, 0.5))
        }
        room.extraHands = []
        room.pose = nil
    }

    func testThePointerAimsThroughTheResolverAndNeedsNoSavedRoute() throws {
        let room = room()
        XCTAssertTrue(room.rig.session.isSpatialActive)
        XCTAssertTrue(room.rig.routes.isEmpty)
        room.hold(.point, 2.4, at: Point(0.5, 0.5))
        XCTAssertEqual(resolver.mode, .fallback)
        let bounds = ChpSpatial.screen.bounds
        let middle = try XCTUnwrap(room.rig.engine.cursor(at: room.now), "no cursor from the resolver's aim")
        XCTAssertEqual(middle.x, bounds.x + bounds.width / 2, accuracy: 60)
        XCTAssertEqual(middle.y, bounds.y + bounds.height / 2, accuracy: 60)
        room.hold(.point, 1.5, at: Point(0.2, 0.3))
        let corner = try XCTUnwrap(room.rig.engine.cursor(at: room.now))
        XCTAssertLessThan(corner.x, middle.x - 200)
        XCTAssertLessThan(corner.y, middle.y - 100)
    }

    func testAPalmAfterAPointClicksWhereTheResolverAims() {
        let room = room()
        room.hold(.point, 2.4)
        XCTAssertEqual(resolver.mode, .fallback, "the resolver answered for the pointing hand")
        room.hold(.palm, 0.5)
        XCTAssertEqual(room.rig.clickCount, 1)
        let bounds = ChpSpatial.screen.bounds
        guard case .click(let point, _)? = room.rig.performed.last(where: { if case .click = $0 { return true } else { return false } }) else { return XCTFail("no click") }
        XCTAssertEqual(point.x, bounds.x + bounds.width / 2, accuracy: 60)
        XCTAssertEqual(point.y, bounds.y + bounds.height / 2, accuracy: 60)
    }

    func testTwoClapsStillOpenMissionControlWithTheResolverOnTheAimPath() {
        let room = room()
        room.hold(.point, 1.5)
        XCTAssertNotNil(resolver.lastOutput, "the resolver was aiming before the clap")
        clap(room)
        room.hold(nil, 0.6)
        XCTAssertEqual(room.rig.performed.filter { $0 == .missionControl }.count, 1, "\(room.rig.performed)")
    }

    func testTwoClapsWhileAskedAreStillSwallowedWithTheResolverOn() {
        let room = room()
        room.say("jarvis close the tab", after: 1)
        XCTAssertTrue(room.rig.engine.isAwaitingConfirmation)
        clap(room)
        XCTAssertFalse(room.rig.performed.contains(.missionControl))
        XCTAssertTrue(room.pending)
    }

    func testTheRadialMenuOpensAndChoosesHelpWithTheResolverOnTheAimPath() {
        let room = room()
        _ = plugin.install(into: room.rig.composition)
        room.openRadialMenu()
        XCTAssertNotNil(resolver.lastOutput, "the menu was summoned from the resolver's aim")
        XCTAssertTrue(room.rig.presenter.events.contains { if case .radialOpened(_, let items) = $0 { return items.count == 8 } else { return false } })
        room.chooseWedge(6, of: 8)
        XCTAssertEqual(room.rig.helpShown, [room.rig.composition.helpLines()])
        XCTAssertTrue(room.rig.composition.helpLines().contains { $0.hasPrefix("Point along your line of sight") }, "the help text knows the spatial pointer is on")
    }

    func testTheRadialMenuStillRunsAPluginWedgeWithTheResolverOn() {
        let room = room()
        _ = plugin.install(into: room.rig.composition)
        room.openRadialMenu()
        room.chooseWedge(7, of: 8)
        XCTAssertTrue(room.rig.presenter.events.contains(.radialConfirmed(7)))
        XCTAssertTrue(plugin.waitForEffect())
        XCTAssertEqual(plugin.effects, [PluginEffect(type: "notify", text: "lights")])
    }

    func testAHandRaisedFromRestDoesNotOpenTheMenuEvenWithTheResolver() {
        let room = room()
        room.hold(.palm, 2.5)
        XCTAssertFalse(room.rig.presenter.events.contains { if case .radialOpened = $0 { return true } else { return false } })
    }

    func testAVoiceConfirmationStillAnswersFromTheHandWithTheResolverOn() {
        let room = room()
        room.hold(.point, 1.5)
        room.say("jarvis close the tab", after: 1)
        XCTAssertTrue(room.rig.engine.isAwaitingConfirmation)
        room.hold(.palm, 1.2)
        room.idle(0.3)
        XCTAssertEqual(room.performed, [.spoken(.closeTab)])
        XCTAssertEqual(room.rig.clickCount, 0, "the palm that confirmed must not click")
    }
}
