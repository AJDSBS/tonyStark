import XCTest
@testable import Perception

final class FaceGeometryTests: XCTestCase {
    let camera = CameraIntrinsics(width: 640, height: 480, horizontalFOVDegrees: 68)

    func testPinholeProjectionRoundTrips() throws {
        let p = Point3D(-120, 45, 700)
        let pixel = try XCTUnwrap(camera.project(p))
        let back = camera.point(sensorPixel: pixel, depth: 700)
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9); XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        let mirrored = camera.mirrored(sensorPixel: pixel)
        let again = camera.sensorPixel(mirrored: mirrored)
        XCTAssertEqual(again.x, pixel.x, accuracy: 1e-9); XCTAssertEqual(again.y, pixel.y, accuracy: 1e-9)
        XCTAssertNil(camera.project(Point3D(0, 0, -10)))
        XCTAssertEqual(CameraIntrinsics.assumed(width: 640, height: 480), camera)
    }

    /// Two eyes 63 mm apart on a head turned 25° and well off the optical axis: the exact solve recovers their depth,
    /// where dividing the spacing by the image separation is several percent off.
    func testMidpointDepthIsExactForATurnedHeadOffAxis() throws {
        let midpoint = Point3D(-260, -120, 650)
        let yaw = 25.0 * .pi / 180
        let lateral = Point3D(cos(yaw), 0, sin(yaw))
        let half = 31.5
        let left = Point3D(midpoint.x + lateral.x * half, midpoint.y, midpoint.z + lateral.z * half)
        let right = Point3D(midpoint.x - lateral.x * half, midpoint.y, midpoint.z - lateral.z * half)
        let rayL = camera.ray(sensorPixel: try XCTUnwrap(camera.project(left)))
        let rayR = camera.ray(sensorPixel: try XCTUnwrap(camera.project(right)))
        let depth = try XCTUnwrap(FaceGeometryEstimator.midpointDepth(rayLeft: rayL, rayRight: rayR, interocularMM: 63, lateralZ: lateral.z))
        XCTAssertEqual(depth, midpoint.z, accuracy: 0.01)
        let separation = hypot(rayL.x - rayR.x, rayL.y - rayR.y)
        let approximate = 63 * sqrt(1 - lateral.z * lateral.z) / separation
        XCTAssertGreaterThan(abs(approximate - midpoint.z), 20, "the shortcut this replaces")
    }

    func testPresenceNeedsSeveralFramesAndFadesWhenStale() {
        let filter = FacePresenceFilter()
        func estimate(_ confidence: Double, _ t: Double) -> FaceEstimate {
            FaceEstimate(time: t, leftEye: Point3D(30, 0, 600), rightEye: Point3D(-30, 0, 600), yaw: 0, pitch: 0, roll: 0,
                         irisDiameterPixels: 9, depthSource: .iris, confidence: confidence)
        }
        filter.record(estimate(1, 0), at: 0)
        XCTAssertFalse(filter.presence(at: 0).present, "one frame is not enough")
        for i in 1...6 { filter.record(estimate(1, Double(i) / 12), at: Double(i) / 12) }
        XCTAssertTrue(filter.presence(at: 0.5).present)
        filter.record(nil, at: 0.6)
        XCTAssertTrue(filter.presence(at: 0.6).present, "one missed frame does not drop presence")
        XCTAssertFalse(filter.presence(at: 2).present, "a stopped camera never leaves a face present")
        XCTAssertEqual(filter.presence(at: 2), .absent(at: 2))
    }

    func testSecondaryWorkWaitsForTheHandButNeverStarves() {
        var throttle = SecondaryWorkThrottle(interval: 0.1, starvation: 3)
        XCTAssertTrue(throttle.shouldRun(at: 0, newerFrameWaiting: false))
        XCTAssertFalse(throttle.shouldRun(at: 0.05, newerFrameWaiting: false), "not due yet")
        XCTAssertFalse(throttle.shouldRun(at: 0.15, newerFrameWaiting: true), "a newer frame's hand result comes first")
        XCTAssertTrue(throttle.shouldRun(at: 0.16, newerFrameWaiting: false))
        XCTAssertFalse(throttle.shouldRun(at: 0.3, newerFrameWaiting: true))
        XCTAssertTrue(throttle.shouldRun(at: 0.47, newerFrameWaiting: true), "after three intervals it runs anyway")
    }
}
