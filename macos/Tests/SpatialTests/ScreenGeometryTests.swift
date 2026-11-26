import XCTest
import Perception
@testable import Spatial

final class ScreenGeometryTests: XCTestCase {
    func testReportedSizesAreKeptWhenPlausible() {
        let size = PhysicalSize.resolve(reportedWidthMM: 597, reportedHeightMM: 336, widthPoints: 2560, heightPoints: 1440)
        XCTAssertEqual(size, PhysicalSize(widthMM: 597, heightMM: 336, source: .reported))
        XCTAssertEqual(size.diagonalInches, 27, accuracy: 0.1)
        XCTAssertFalse(size.isGuess)
    }

    func testBogusEDIDFallsBackToAnAssumedDensity() {
        let reports: [(Double?, Double?)] = [(nil, nil), (0, 0), (16, 9), (160, 90), (5000, 2812), (597, 597), (.nan, 336)]
        for (w, h) in reports {
            let size = PhysicalSize.resolve(reportedWidthMM: w, reportedHeightMM: h, widthPoints: 1920, heightPoints: 1080)
            XCTAssertEqual(size.source, .assumedDensity, "\(String(describing: w)) × \(String(describing: h))")
            XCTAssertEqual(size.widthMM, 1920 / PhysicalSize.assumedPointsPerInch * 25.4, accuracy: 0.01)
        }
        XCTAssertEqual(PhysicalSize.resolve(reportedWidthMM: 1600, reportedHeightMM: 900, widthPoints: 1920, heightPoints: 1080).source, .reported,
                       "a 72-inch TV is a plausible report")
        XCTAssertEqual(PhysicalSize.resolve(reportedWidthMM: 2657, reportedHeightMM: 1494, widthPoints: 1920, heightPoints: 1080).source, .reported,
                       "a 120-inch projector that reports its size is believed")
    }

    func testProviderResolvesThroughTheSamePlausibilityChecks() {
        struct Fake: DisplaySizeProviding {
            var displayIDs: [UInt32] { [1, 2] }
            func bounds(of id: UInt32) -> DesktopRect? { DesktopRect(x: id == 1 ? 0 : 1512, y: 0, width: id == 1 ? 1512 : 1920, height: id == 1 ? 982 : 1080) }
            func reportedSizeMM(of id: UInt32) -> (width: Double, height: Double)? { id == 1 ? (302, 196) : (0, 0) }
        }
        XCTAssertEqual(Fake().physicalSize(of: 1)?.source, .reported)
        XCTAssertEqual(Fake().physicalSize(of: 2)?.source, .assumedDensity)
    }

    let plane = ScreenPlane(centre: Vec3(0, 100, 0), right: Vec3(-1, 0, 0), down: Vec3(0, 1, 0), widthMM: 300, heightMM: 200)

    func testPlaneCoordinatesRoundTrip() {
        for (s, t) in [(0.0, 0.0), (0.25, 0.75), (1.0, 1.0)] {
            let n = plane.normalized(plane.point(s: s, t: t))
            XCTAssertEqual(n.s, s, accuracy: 1e-9); XCTAssertEqual(n.t, t, accuracy: 1e-9)
        }
        XCTAssertTrue(plane.isInFront(Vec3(0, 0, 600)))
        XCTAssertFalse(plane.isInFront(Vec3(0, 0, -600)))
    }

    func testRayHitsWhereItPoints() throws {
        let eye = Vec3(0, -100, 600)
        let target = plane.point(s: 0.3, t: 0.6)
        let hit = try XCTUnwrap(RayCaster.intersect(Ray(origin: eye, through: Vec3.mix(eye, target, 0.4)), plane, displayID: 7))
        XCTAssertTrue(hit.inside)
        XCTAssertEqual(hit.s, 0.3, accuracy: 1e-9); XCTAssertEqual(hit.t, 0.6, accuracy: 1e-9)
        XCTAssertEqual(hit.distance, eye.distance(to: target), accuracy: 1e-6)
        XCTAssertNil(RayCaster.intersect(Ray(origin: eye, direction: Vec3(0, 0, 1)), plane), "pointing away from the screen")
    }

    func testPickPrefersTheNearerScreenAndClampsIntoGaps() throws {
        let right = ScreenPlane(centre: Vec3(-320, 100, 0), right: Vec3(-1, 0, 0), down: Vec3(0, 1, 0), widthMM: 300, heightMM: 200)
        let screens: [(id: UInt32, plane: ScreenPlane)] = [(1, plane), (2, right)]
        let eye = Vec3(-160, 0, 600)
        let gap = Vec3(-160, 100, 0)
        let picked = try XCTUnwrap(RayCaster.pick(Ray(origin: eye, through: Vec3.mix(eye, gap, 0.5)), screens: screens, gapTolerance: 0.05))
        XCTAssertFalse(picked.s > 1 || picked.s < 0, "aiming into the 20 mm gap lands on the nearer edge")
        XCTAssertNil(RayCaster.pick(Ray(origin: eye, through: Vec3.mix(eye, Vec3(-160, 1000, 0), 0.5)), screens: screens, gapTolerance: 0.05))
        let inside = try XCTUnwrap(RayCaster.pick(Ray(origin: eye, through: Vec3.mix(eye, right.point(s: 0.5, t: 0.5), 0.5)), screens: screens, gapTolerance: 0.05))
        XCTAssertEqual(inside.displayID, 2)
        XCTAssertTrue(inside.inside)
    }
}
