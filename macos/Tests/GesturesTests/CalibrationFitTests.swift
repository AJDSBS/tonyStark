import XCTest
@testable import Gestures
import Perception

final class CalibrationFitTests: XCTestCase {
    private let desktop = [Point(0.1, 0.1), Point(0.9, 0.1), Point(0.9, 0.9), Point(0.1, 0.9), Point(0.5, 0.5)]
    private func camera(_ p: Point) -> Point { Point(0.3 + 0.4 * p.x, 0.2 + 0.3 * p.y) }

    func testFourPointsFitExactly() throws {
        let corners = Array(desktop.prefix(4))
        let fit = try XCTUnwrap(Calibration.fit(camera: corners.map(camera), desktop: corners))
        XCTAssertEqual(fit.rms, 0, accuracy: 1e-12)
        let mapped = try XCTUnwrap(fit.calibration.map(camera(Point(0.3, 0.7))))
        XCTAssertEqual(mapped.x, 0.3, accuracy: 1e-6); XCTAssertEqual(mapped.y, 0.7, accuracy: 1e-6)
    }

    func testMoreCapturesGiveALeastSquaresFitWithSmallResidualsForACleanMapping() throws {
        let fit = try XCTUnwrap(Calibration.fit(camera: desktop.map(camera), desktop: desktop))
        XCTAssertLessThan(fit.rms, 1e-6)
    }

    func testABadCaptureIsTheWorstResidual() throws {
        var captures = desktop.map(camera)
        captures[4] = Point(captures[4].x + 0.08, captures[4].y - 0.06)
        let fit = try XCTUnwrap(Calibration.fit(camera: captures, desktop: desktop))
        XCTAssertGreaterThan(fit.worst.residual, 0.01)
        let plan = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 2560, heightPoints: 1440, widthMM: 597, heightMM: 336))
        XCTAssertEqual(plan.targets.count, 5)
    }

    func testABowedMappingIsFollowedBetterThanThePerspectiveFitAlone() throws {
        func bowed(_ p: Point) -> Point { Point(0.3 + 0.4 * p.x, 0.2 + 0.3 * p.y + 0.06 * sin(.pi * p.x) * (1 - p.y)) }
        let targets = [Point(0.1, 0.1), Point(0.5, 0.1), Point(0.9, 0.1), Point(0.9, 0.5), Point(0.5, 0.5), Point(0.1, 0.5), Point(0.1, 0.9), Point(0.5, 0.9), Point(0.9, 0.9)]
        let fit = try XCTUnwrap(Calibration.fit(camera: targets.map(bowed), desktop: targets))
        let between = Point(0.3, 0.3)
        let mapped = try XCTUnwrap(fit.calibration.map(bowed(between)))
        XCTAssertLessThan(mapped.distance(to: between), 0.03)
    }

    func testCollinearCapturesCannotBeFitted() {
        let row = (0..<5).map { Point(0.1 + 0.2 * Double($0), 0.5) }
        XCTAssertNil(Calibration.fit(camera: row, desktop: desktop))
    }

    func testNonFiniteCapturesAreRejected() {
        var captures = desktop.map(camera)
        captures[2] = Point(.nan, 0.3)
        XCTAssertNil(Calibration.fit(camera: captures, desktop: desktop))
    }
}

final class CalibrationPlanTests: XCTestCase {
    func testEveryDisplayGetsTheFourCornersAndTheMiddle() {
        for geometry in [DisplayGeometry(widthPoints: 1366, heightPoints: 768, widthMM: 223, heightMM: 125),
                         DisplayGeometry(widthPoints: 1440, heightPoints: 900, widthMM: 286, heightMM: 179)] {
            let plan = CalibrationPlan.make(for: geometry)
            XCTAssertEqual(plan.targets.count, 5, "\(geometry.sizeClass)")
            XCTAssertTrue(plan.targets.contains { $0.name == "center" })
        }
    }

    func testWideAndLargeDisplaysGetMoreTargets() {
        let ultrawide = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 3440, heightPoints: 1440, widthMM: 790, heightMM: 330))
        XCTAssertEqual(ultrawide.targets.count, 7)
        let projector = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 1920, heightPoints: 1080, declaredLarge: true))
        XCTAssertEqual(projector.targets.count, 9)
    }

    func testSizeClassFollowsPhysicalSizeThenPixels() {
        XCTAssertEqual(DisplayGeometry(widthPoints: 1366, heightPoints: 768, widthMM: 223, heightMM: 125).sizeClass, .compact)
        XCTAssertEqual(DisplayGeometry(widthPoints: 3840, heightPoints: 2160, widthMM: 1218, heightMM: 685).sizeClass, .large)
        XCTAssertEqual(DisplayGeometry(widthPoints: 2560, heightPoints: 1440).sizeClass, .desktop)
        XCTAssertEqual(DisplayGeometry(widthPoints: 1920, heightPoints: 1080, declaredLarge: true).sizeClass, .large)
    }

    func testTheRecaptureAsksForATargetOnlyWhenOneIsFarOff() throws {
        let plan = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 2560, heightPoints: 1440))
        func camera(_ p: Point) -> Point { Point(0.3 + 0.4 * p.x, 0.2 + 0.3 * p.y) }
        var captures = plan.targets.map { camera($0.position) }
        XCTAssertNil(plan.recapture(try XCTUnwrap(plan.fit(captures))))
        captures[1] = Point(captures[1].x + 0.3, captures[1].y)
        let fit = try XCTUnwrap(plan.fit(captures))
        XCTAssertNotNil(plan.recapture(fit))
    }
}
