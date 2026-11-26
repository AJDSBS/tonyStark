import XCTest
import Hologram

enum ViewingAngleSizingBridge {
    static func degrees(points: Double, distance: Double, mmpp: Double) -> Double {
        2 * atan(points * mmpp / 2 / distance) * 180 / .pi
    }
}

final class SizingTests: XCTestCase {
    func testTheSameAngleOnANotebookAndAProjector() {
        var notebook = HologramSizer(), projector = HologramSizer()
        notebook.update(distanceMM: 550, millimetresPerPoint: 0.195, at: 0)
        projector.update(distanceMM: 3500, millimetresPerPoint: 1.384, at: 0)
        for degrees in [0.3, 1.3, 4.6, 7.4, 11.0] {
            let a = ViewingAngleSizingBridge.degrees(points: notebook.points(degrees), distance: 550, mmpp: 0.195)
            let b = ViewingAngleSizingBridge.degrees(points: projector.points(degrees), distance: 3500, mmpp: 1.384)
            XCTAssertEqual(a, degrees, accuracy: degrees * 0.01)
            XCTAssertEqual(b, degrees, accuracy: degrees * 0.06, "projector, \(degrees)°")
        }
    }

    func testTextNeverDropsBelowTheMinimumFontAndStrokesStayVisible() {
        var tiny = HologramSizer()
        tiny.update(distanceMM: 300, millimetresPerPoint: 0.25, at: 0)
        XCTAssertGreaterThanOrEqual(tiny.fontPoints(0.1), HologramSizer().viewing.configuration.minimumFontPoints)
        XCTAssertGreaterThanOrEqual(tiny.strokePoints(0.001), 1)
    }

    func testTheScaleMovesSmoothlyAndHoldsWithoutADistance() {
        var sizer = HologramSizer()
        sizer.update(distanceMM: 550, millimetresPerPoint: 0.195, at: 0)
        let before = sizer.scale
        sizer.update(distanceMM: 900, millimetresPerPoint: 0.195, at: 0.1)
        XCTAssertLessThan(sizer.scale, before * 1.2, "does not jump")
        let mid = sizer.scale
        sizer.update(distanceMM: nil, millimetresPerPoint: 0.195, at: 5)
        XCTAssertEqual(sizer.scale, mid)
        for step in 1...100 { sizer.update(distanceMM: 900, millimetresPerPoint: 0.195, at: 5 + Double(step) * 0.1) }
        XCTAssertEqual(sizer.scale, 900 / 550, accuracy: 0.05)
    }
}
