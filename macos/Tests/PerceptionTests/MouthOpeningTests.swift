import XCTest
@testable import Perception

final class MouthOpeningTests: XCTestCase {
    let camera = CameraIntrinsics(width: 640, height: 480, horizontalFOVDegrees: 68)

    private func face(gap: Double, width: Double) -> TrackedFace {
        var landmarks = [Point](repeating: Point(0.5, 0.5), count: FaceLandmark.count)
        landmarks[FaceLandmark.upperLipInner] = Point(0.5, 0.6)
        landmarks[FaceLandmark.lowerLipInner] = Point(0.5, 0.6 + gap / 480)
        landmarks[FaceLandmark.mouthCorners[0]] = Point(0.5 - width / 2 / 640, 0.6)
        landmarks[FaceLandmark.mouthCorners[1]] = Point(0.5 + width / 2 / 640, 0.6)
        return TrackedFace(landmarks: landmarks)
    }

    func testOpeningIsTheLipGapOverTheMouthWidth() throws {
        XCTAssertEqual(try XCTUnwrap(FaceGeometryEstimator.mouthOpening(face(gap: 0, width: 60), camera: camera)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(FaceGeometryEstimator.mouthOpening(face(gap: 18, width: 60), camera: camera)), 0.3, accuracy: 1e-9)
    }

    func testOpeningDoesNotDependOnHowFarTheFaceIs() throws {
        let near = try XCTUnwrap(FaceGeometryEstimator.mouthOpening(face(gap: 24, width: 80), camera: camera))
        let far = try XCTUnwrap(FaceGeometryEstimator.mouthOpening(face(gap: 12, width: 40), camera: camera))
        XCTAssertEqual(near, far, accuracy: 1e-9)
    }

    func testUnresolvedLipsGiveNoReading() {
        XCTAssertNil(FaceGeometryEstimator.mouthOpening(face(gap: 5, width: 0), camera: camera))
    }
}
