import XCTest
@testable import Hologram
import Intent

final class TessellatorTests: XCTestCase {
    private func scene() -> HologramScene {
        var state = HologramState()
        state.displays = [1: CGRect(x: 0, y: 0, width: 1470, height: 956)]
        state.mainDisplay = 1
        state.panels = [PanelModel(title: "CPU", value: "10%", sparkline: [0, 0.5, 1], warning: false)]
        state.handle(.radialOpened(center: CGPoint(x: 700, y: 480), items: RadialMenuItem.defaults), at: 0)
        state.handle(.windowLifted(WindowPreview(windowID: 4, title: "t", appName: "a", frame: CGRect(x: 100, y: 100, width: 500, height: 300), displayID: 1)), at: 0)
        state.handle(.transform(zoom: 1.2, rotation: 0.3, center: CGPoint(x: 700, y: 480)), at: 0)
        return state.scene(at: 0.5)
    }

    func testTrianglesAreWholeAndFinite() {
        let geometry = SceneTessellator.build(scene())
        XCTAssertEqual(geometry.vertices.count % SceneGeometry.floatsPerVertex, 0)
        XCTAssertEqual((geometry.vertices.count / SceneGeometry.floatsPerVertex) % 3, 0)
        XCTAssertTrue(geometry.vertices.allSatisfy { $0.isFinite })
        XCTAssertGreaterThan(geometry.vertexCount, 1000)
    }

    func testAnEmptySceneHasNoGeometry() {
        XCTAssertEqual(SceneTessellator.build(HologramScene()).vertexCount, 0)
    }

    func testOriginShiftsEverythingByTheWindowCorner() {
        let scene = scene()
        let a = SceneTessellator.build(scene, origin: .zero), b = SceneTessellator.build(scene, origin: CGPoint(x: 1470, y: 100))
        XCTAssertEqual(a.vertices.count, b.vertices.count)
        let width = SceneGeometry.floatsPerVertex
        for i in stride(from: 0, to: a.vertices.count, by: width) {
            XCTAssertEqual(a.vertices[i] - b.vertices[i], 1470, accuracy: 0.01)
            XCTAssertEqual(a.vertices[i + 1] - b.vertices[i + 1], 100, accuracy: 0.01)
        }
    }

    func testARingStaysOnItsRadius() {
        var scene = HologramScene()
        scene.rings.append(HologramRing(center: CGPoint(x: 300, y: 300), radius: 100, lineWidth: 2, color: .cyan))
        let geometry = SceneTessellator.build(scene)
        let width = SceneGeometry.floatsPerVertex
        for i in stride(from: 0, to: geometry.vertices.count, by: width) {
            XCTAssertEqual(hypot(Double(geometry.vertices[i]) - 300, Double(geometry.vertices[i + 1]) - 300), 100, accuracy: 1.2)
        }
    }

    func testWindowQuadsCarryAThumbnailQuadByWindowId() {
        let geometry = SceneTessellator.build(scene())
        XCTAssertEqual(Array(geometry.textured.keys), [4])
        XCTAssertEqual(geometry.textured[4]?.count, 6 * SceneGeometry.floatsPerVertex)
    }

    func testTheCostModelCountsWhatIsActuallyTessellated() {
        let scene = scene()
        let cost = FrameCostModel.estimate(scene, displaySize: CGSize(width: 1470, height: 956), backingScale: 2)
        XCTAssertGreaterThanOrEqual(cost.vertices, SceneTessellator.build(scene).vertexCount)
        XCTAssertEqual(cost.drawCalls, 3, "geometry, one thumbnail, the text layer")
    }

    func testReduceTransparencyDropsGlowAndGrid() {
        var state = HologramState()
        state.reduceTransparency = true
        state.handle(.radialOpened(center: CGPoint(x: 700, y: 480), items: RadialMenuItem.defaults), at: 0)
        let scene = state.scene(at: 0.5)
        XCTAssertTrue(scene.glows.isEmpty); XCTAssertTrue(scene.grids.isEmpty); XCTAssertFalse(scene.arcs.isEmpty)
    }
}
