import XCTest
import Hologram
import Intent

final class RadialMenuTests: XCTestCase {
    private func items(_ count: Int) -> [RadialMenuItem] {
        (0..<count).map { RadialMenuItem(id: "item\($0)", title: "Item \($0)", symbol: "circle", action: .builtin("dismiss")) }
    }

    func testWedgesAreCentredClockwiseFromTwelveOClock() {
        XCTAssertEqual(RadialMenuGeometry.centreDegrees(of: 0, count: 6), 0)
        XCTAssertEqual(RadialMenuGeometry.centreDegrees(of: 1, count: 6), 60)
        XCTAssertEqual(RadialMenuGeometry.centreDegrees(of: 3, count: 6), 180)
        XCTAssertEqual(RadialMenuGeometry.spanDegrees(count: 8), 45)
        XCTAssertEqual(RadialMenuGeometry.angleDegrees(of: CGPoint(x: 0, y: -10)), 0, accuracy: 1e-9)
        XCTAssertEqual(RadialMenuGeometry.angleDegrees(of: CGPoint(x: 10, y: 0)), 90, accuracy: 1e-9)
        XCTAssertEqual(RadialMenuGeometry.angleDegrees(of: CGPoint(x: 0, y: 10)), 180, accuracy: 1e-9)
        XCTAssertEqual(RadialMenuGeometry.angleDegrees(of: CGPoint(x: -10, y: 0)), 270, accuracy: 1e-9)
    }

    func testEveryWedgeCentreHitsItsOwnIndexAndTheBoundaryBelongsToTheNextWedge() {
        for count in 2...12 {
            for index in 0..<count {
                let centre = RadialMenuGeometry.centreDegrees(of: index, count: count)
                XCTAssertEqual(RadialMenuGeometry.index(forAngleDegrees: centre, count: count), index, "n=\(count) i=\(index)")
                let half = RadialMenuGeometry.spanDegrees(count: count) / 2
                XCTAssertEqual(RadialMenuGeometry.index(forAngleDegrees: centre - half + 0.01, count: count), index)
                XCTAssertEqual(RadialMenuGeometry.index(forAngleDegrees: centre + half - 0.01, count: count), index)
            }
        }
        XCTAssertEqual(RadialMenuGeometry.index(forAngleDegrees: 359.9, count: 6), 0, "the first wedge straddles twelve o'clock")
    }

    func testTheDeadZoneHighlightsNothing() {
        XCTAssertNil(RadialMenuGeometry.index(forOffset: CGPoint(x: 3, y: -3), count: 6, deadZoneRadius: 10))
        XCTAssertEqual(RadialMenuGeometry.index(forOffset: CGPoint(x: 0, y: -30), count: 6, deadZoneRadius: 10), 0)
        XCTAssertEqual(RadialMenuGeometry.index(forOffset: CGPoint(x: 30, y: 0), count: 4, deadZoneRadius: 10), 1)
    }

    func testDrawnWedgesAgreeWithTheConventionAwayFromTheGaps() {
        let design = HologramDesign(), sizer = HologramSizer()
        for count in 2...12 {
            let layout = RadialMenuLayout(center: CGPoint(x: 500, y: 400), items: items(count), design: design, sizer: sizer)
            var checked = 0
            for degrees in stride(from: 0.25, to: 360, by: 0.5) {
                let span = RadialMenuGeometry.spanDegrees(count: count)
                let fromBoundary = abs(((degrees + span / 2).truncatingRemainder(dividingBy: span)) - 0)
                guard fromBoundary > 1.5, span - fromBoundary > 1.5 else { continue }
                let radius = (layout.innerRadius + layout.outerRadius) / 2
                let point = CGPoint(x: 500 + radius * sin(degrees * .pi / 180), y: 400 - radius * cos(degrees * .pi / 180))
                XCTAssertEqual(layout.wedge(containing: point), RadialMenuGeometry.index(forAngleDegrees: degrees, count: count), "n=\(count) at \(degrees)°")
                checked += 1
            }
            XCTAssertGreaterThan(checked, 100)
            XCTAssertNil(layout.wedge(containing: CGPoint(x: 500, y: 400)), "dead zone")
            XCTAssertNil(layout.wedge(containing: CGPoint(x: 500, y: 400 - layout.outerRadius * 1.2)), "outside")
        }
    }

    func testLayoutScalesWithViewingAngleSizing() {
        var near = HologramSizer(), far = HologramSizer()
        near.update(distanceMM: 550, millimetresPerPoint: 0.195, at: 0)
        far.update(distanceMM: 3500, millimetresPerPoint: 1.38, at: 0)
        let design = HologramDesign()
        let a = RadialMenuLayout(center: .zero, items: items(6), design: design, sizer: near)
        let b = RadialMenuLayout(center: .zero, items: items(6), design: design, sizer: far)
        func degrees(_ layout: RadialMenuLayout, distance: Double, mmpp: Double) -> Double {
            ViewingAngleSizingBridge.degrees(points: layout.outerRadius, distance: distance, mmpp: mmpp)
        }
        XCTAssertEqual(degrees(a, distance: 550, mmpp: 0.195), design.radialOuter, accuracy: 0.05)
        XCTAssertEqual(degrees(b, distance: 3500, mmpp: 1.38), design.radialOuter, accuracy: design.radialOuter * 0.06)
    }
}
