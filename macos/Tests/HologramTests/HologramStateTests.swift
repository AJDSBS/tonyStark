import XCTest
import Hologram
import Intent

final class HologramStateTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1470, height: 956)

    private func state() -> HologramState {
        var state = HologramState()
        state.displays = [1: display, 2: CGRect(x: 1470, y: 0, width: 1920, height: 1080)]
        state.mainDisplay = 1
        return state
    }

    private func preview() -> WindowPreview {
        WindowPreview(windowID: 7, title: "Notes", appName: "Notes", frame: CGRect(x: 100, y: 100, width: 600, height: 400), displayID: 1)
    }

    func testIdleIsAnEmptySceneAndStaysThatWay() {
        var state = state()
        XCTAssertTrue(state.scene(at: 0).isEmpty)
        XCTAssertTrue(state.scene(at: 100).isEmpty)
        XCTAssertFalse(state.wantsMetrics)
    }

    func testVoiceStatusToastsStayReadableLongerThanGestureLabels() {
        var state = state()
        state.handle(.voiceStatus("HEARD · CLOSE THIS"), at: 0)
        XCTAssertTrue(state.scene(at: HologramState.toastDuration + 0.2).texts.contains { $0.string == "HEARD · CLOSE THIS" })
        XCTAssertFalse(state.scene(at: HologramState.voiceToastDuration + 0.2).texts.contains { $0.string == "HEARD · CLOSE THIS" })
    }

    func testTheRadialMenuOpensHighlightsConfirmsAndCloses() {
        var state = state()
        state.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: RadialMenuItem.defaults), at: 0)
        XCTAssertTrue(state.wantsMetrics)
        let opening = state.scene(at: 0.05)
        let open = state.scene(at: 0.5)
        XCTAssertEqual(open.arcs.count, RadialMenuItem.defaults.count)
        XCTAssertEqual(open.symbols.count, RadialMenuItem.defaults.count)
        XCTAssertEqual(open.texts.map(\.string), RadialMenuItem.defaults.map(\.title))
        XCTAssertLessThan(opening.arcs[0].fill.alpha, open.arcs[0].fill.alpha, "fades in")
        state.handle(.radialHighlighted(2), at: 0.5)
        let early = state.scene(at: 0.53), late = state.scene(at: 0.9)
        XCTAssertGreaterThan(early.arcs[2].fill.alpha, open.arcs[2].fill.alpha)
        XCTAssertGreaterThan(late.arcs[2].fill.alpha, early.arcs[2].fill.alpha, "eases toward the highlight")
        XCTAssertEqual(late.arcs[1].fill.alpha, open.arcs[1].fill.alpha, accuracy: 0.01, "other wedges stay put")
        state.handle(.radialHighlighted(nil), at: 1.0)
        XCTAssertLessThan(state.scene(at: 1.5).arcs[2].fill.alpha, late.arcs[2].fill.alpha)
        state.handle(.radialConfirmed(2), at: 1.5)
        state.handle(.radialClosed, at: 1.5)
        XCTAssertFalse(state.scene(at: 1.55).isEmpty)
        XCTAssertTrue(state.scene(at: 1.8).isEmpty)
        XCTAssertFalse(state.wantsMetrics)
    }

    func testArcsKeepTheSharedGeometryAtAnyItemCount() {
        for count in [3, 6, 9, 12] {
            var state = state()
            let items = (0..<count).map { RadialMenuItem(id: "i\($0)", title: "I\($0)", symbol: "circle", action: .builtin("dismiss")) }
            state.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: items), at: 0)
            let scene = state.scene(at: 1)
            for arc in scene.arcs {
                let centre = (arc.startAngle + arc.endAngle) / 2 * 180 / .pi
                XCTAssertEqual(centre, RadialMenuGeometry.centreDegrees(of: arc.tag!, count: count), accuracy: 1e-6)
                XCTAssertLessThan((arc.endAngle - arc.startAngle) * 180 / .pi, RadialMenuGeometry.spanDegrees(count: count))
            }
        }
    }

    func testPanelsAppearBesideTheMenuAndStayOnTheDisplay() {
        var state = state()
        state.panels = (0..<5).map { PanelModel(title: "P\($0)", value: "1", sparkline: [0, 0.5, 1], warning: $0 == 4) }
        state.handle(.radialOpened(center: CGPoint(x: 1400, y: 900), items: RadialMenuItem.defaults), at: 0)
        let scene = state.scene(at: 1)
        let panels = scene.quads.filter { $0.style == .panel }
        XCTAssertEqual(panels.count, 5)
        for panel in panels {
            XCTAssertGreaterThanOrEqual(panel.center.x - panel.size.width / 2, display.minX)
            XCTAssertLessThanOrEqual(panel.center.x + panel.size.width / 2, display.maxX)
            XCTAssertLessThanOrEqual(panel.center.y + panel.size.height / 2, display.maxY)
        }
        XCTAssertEqual(scene.polylines.filter { $0.points.count == 3 }.count, 5)
    }

    func testTheWindowCardFollowsTheHandAndLeavesAGhost() {
        var state = state()
        state.handle(.windowLifted(preview()), at: 0)
        _ = state.scene(at: 0.3)
        state.handle(.windowMoved(to: CGPoint(x: 900, y: 600)), at: 0.3)
        var scene = state.scene(at: 1.5)
        let ghost = scene.quads.first { $0.style == .ghost }, card = scene.quads.first { $0.style == .window }
        XCTAssertEqual(ghost?.center, CGPoint(x: 400, y: 300))
        XCTAssertEqual(ghost?.size, CGSize(width: 600, height: 400))
        XCTAssertEqual(card?.windowID, 7)
        XCTAssertEqual(Double(card?.center.x ?? 0), 900, accuracy: 3)
        XCTAssertEqual(Double(card?.center.y ?? 0), 600, accuracy: 3)
        XCTAssertTrue(scene.texts.contains { $0.string == "Notes — Notes" })
        state.handle(.windowDropped, at: 1.5)
        scene = state.scene(at: 3.5)
        XCTAssertTrue(scene.isEmpty)
    }

    func testFlickAndTossCarryTheCardAwayAndEndEmpty() {
        var flick = state()
        flick.handle(.windowLifted(preview()), at: 0)
        flick.handle(.windowMoved(to: CGPoint(x: 1300, y: 500)), at: 0.2)
        _ = flick.scene(at: 0.6)
        flick.handle(.windowSent(to: 2), at: 0.6)
        let mid = flick.scene(at: 0.9).quads.first { $0.style == .window }
        XCTAssertGreaterThan(Double(mid?.center.x ?? 0), 1350, "heading for the other display")
        XCTAssertTrue(flick.scene(at: 2).isEmpty)

        var toss = state()
        toss.handle(.windowLifted(preview()), at: 0)
        toss.handle(.windowMoved(to: CGPoint(x: 700, y: 600)), at: 0.2)
        _ = toss.scene(at: 0.6)
        toss.handle(.windowTossed(velocity: CGPoint(x: 0, y: -2500)), at: 0.6)
        let flying = toss.scene(at: 0.8).quads.first { $0.style == .window }
        XCTAssertLessThan(Double(flying?.center.y ?? 1000), 560, "flies upward")
        XCTAssertTrue(toss.scene(at: 2).isEmpty)
    }

    func testTheTransformReadoutShowsZoomAndRotationThenFades() {
        var state = state()
        state.handle(.transform(zoom: 1.5, rotation: 0.5, center: CGPoint(x: 700, y: 480)), at: 0)
        let scene = state.scene(at: 0.3)
        XCTAssertEqual(scene.rings.count, 2)
        XCTAssertEqual(scene.polylines.count, 24)
        XCTAssertTrue(scene.texts.contains { $0.string.hasPrefix("×1.50") })
        let bigger = { () -> Double in var s = self.state(); s.handle(.transform(zoom: 2, rotation: 0, center: .zero), at: 0); return s.scene(at: 0.3).rings[0].radius }()
        XCTAssertGreaterThan(bigger, scene.rings[0].radius)
        state.handle(.transformEnded, at: 0.4)
        XCTAssertTrue(state.scene(at: 1).isEmpty)
    }

    func testRecognizedGesturesToastTheirNameThenGoQuiet() {
        var state = state()
        state.handle(.recognized("missionControl"), at: 0)
        let scene = state.scene(at: 0.4)
        XCTAssertEqual(scene.texts.first?.string, "MISSION CONTROL")
        XCTAssertEqual(Double(scene.texts.first?.position.x ?? 0), display.midX, accuracy: 1)
        XCTAssertTrue(state.scene(at: 3).isEmpty)
    }

    func testDismissAndSpaceSwipeDrawAShortFlourish() {
        var state = state()
        state.handle(.dismissed, at: 0)
        XCTAssertEqual(state.scene(at: 0.2).rings.count, 1)
        XCTAssertTrue(state.scene(at: 1).isEmpty)
        state.handle(.spaceSwiped(.right), at: 2)
        let right = state.scene(at: 2.2).polylines
        state.handle(.spaceSwiped(.left), at: 5)
        let left = state.scene(at: 5.2).polylines
        XCTAssertEqual(right.count, 3); XCTAssertEqual(left.count, 3)
        XCTAssertGreaterThan(right[0].points[1].x, right[0].points[0].x, "chevrons point right")
        XCTAssertLessThan(left[0].points[1].x, left[0].points[0].x, "chevrons point left")
        XCTAssertTrue(state.scene(at: 7).isEmpty)
    }

    func testEffectsLevelsDropDecorationBeforeContent() {
        func build(_ level: EffectsLevel) -> HologramScene {
            var state = state()
            state.effects = level
            state.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: RadialMenuItem.defaults), at: 0)
            state.handle(.windowLifted(preview()), at: 0)
            state.handle(.windowMoved(to: CGPoint(x: 300, y: 300)), at: 0.1)
            _ = state.scene(at: 0.3)
            state.handle(.windowMoved(to: CGPoint(x: 900, y: 300)), at: 0.4)
            return state.scene(at: 0.6)
        }
        let full = build(.full), noTrails = build(.noTrails), noGlow = build(.noGlow), minimal = build(.minimal)
        XCTAssertTrue(full.polylines.contains { $0.isTrail }); XCTAssertFalse(noTrails.polylines.contains { $0.isTrail })
        XCTAssertFalse(full.glows.isEmpty); XCTAssertFalse(noTrails.glows.isEmpty); XCTAssertTrue(noGlow.glows.isEmpty)
        XCTAssertFalse(noGlow.grids.isEmpty); XCTAssertTrue(minimal.grids.isEmpty)
        XCTAssertEqual(minimal.arcs.count, full.arcs.count); XCTAssertEqual(minimal.texts.count, full.texts.count)
    }

    func testReduceMotionSnapsTheCardAndTheMenu() {
        var state = state()
        state.reduceMotion = true
        state.handle(.windowLifted(preview()), at: 0)
        state.handle(.windowMoved(to: CGPoint(x: 900, y: 600)), at: 0.01)
        let card = state.scene(at: 0.02).quads.first { $0.style == .window }
        XCTAssertEqual(Double(card?.center.x ?? 0), 900, accuracy: 1)
        XCTAssertEqual(card?.tiltX, 0); XCTAssertEqual(card?.rotation, 0)
    }

    func testReduceTransparencyMakesPlatesMoreOpaque() {
        func alpha(_ reduce: Bool) -> Float {
            var state = state()
            state.reduceTransparency = reduce
            state.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: RadialMenuItem.defaults), at: 0)
            return state.scene(at: 1).arcs[0].fill.alpha
        }
        XCTAssertGreaterThan(alpha(true), alpha(false) * 2)
    }

    func testViewingDistanceResizesTheMenu() {
        var near = state(), far = state()
        near.updateViewing(distanceMM: 550, millimetresPerPoint: 0.195, at: 0)
        far.updateViewing(distanceMM: 3500, millimetresPerPoint: 1.384, at: 0)
        for s in [0] { _ = s; near.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: RadialMenuItem.defaults), at: 0); far.handle(.radialOpened(center: CGPoint(x: 700, y: 500), items: RadialMenuItem.defaults), at: 0) }
        let a = near.scene(at: 1).arcs[0].outerRadius, b = far.scene(at: 1).arcs[0].outerRadius
        XCTAssertEqual(b / a, (3500 / 550) * (0.195 / 1.384), accuracy: 0.05)
    }
}
