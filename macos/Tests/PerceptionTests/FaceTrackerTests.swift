import XCTest
import Foundation
import Perception

#if canImport(AppKit)
import AppKit

/// The real Face Landmarker through the native bridge, on MediaPipe's public portrait.jpg fixture.
final class FaceTrackerTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func tracker() throws -> FaceLandmarkTracker {
        let assets = root.appendingPathComponent("vendor/mediapipe")
        guard FileManager.default.fileExists(atPath: assets.appendingPathComponent("face_landmarker.task").path) else {
            throw XCTSkip("Run python3 scripts/fetch-tracker.py to fetch the face model")
        }
        return try FaceLandmarkTracker(libraryPath: assets.appendingPathComponent("libmediapipe.dylib").path,
                                       modelPath: assets.appendingPathComponent("face_landmarker.task").path, delegate: .cpu)
    }

    func testBlankFramesDoNotInventFaces() throws {
        let detector = try tracker()
        let pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        try pixels.withUnsafeBufferPointer { buffer in
            XCTAssertTrue(try detector.detect(bgra: buffer.baseAddress!, width: 64, height: 64, stride: 256, time: 1).isEmpty)
        }
    }

    func testPortraitGivesIrisesHeadPoseAndAPlausibleDepth() throws {
        let path = ProcessInfo.processInfo.environment["TONYSTARK_PORTRAIT_IMAGE"] ?? root.appendingPathComponent("vendor/fixtures/portrait.jpg").path
        guard FileManager.default.fileExists(atPath: path) else { throw XCTSkip("Run scripts/fetch-fixtures.sh for portrait.jpg") }
        let detector = try tracker()
        let image = try XCTUnwrap(NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let width = image.width, height = image.height, stride = width * 4
        var pixels = [UInt8](repeating: 0, count: stride * height)
        let faces = try pixels.withUnsafeMutableBytes { bytes -> [TrackedFace] in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return try detector.detect(bgra: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self), width: width, height: height, stride: stride, time: 1)
        }
        let face = try XCTUnwrap(faces.first)
        XCTAssertEqual(face.landmarks.count, FaceLandmark.count)
        XCTAssertNotNil(face.transform)
        var estimator = FaceGeometryEstimator(intrinsics: .assumed(width: Double(width), height: Double(height)))
        let estimate = try XCTUnwrap(estimator.estimate(face, at: 1))
        XCTAssertLessThan(abs(estimate.yaw), 0.3, "the portrait faces the camera")
        let spacing = hypot(estimate.leftEye.x - estimate.rightEye.x, estimate.leftEye.y - estimate.rightEye.y)
        XCTAssertEqual(spacing, 63, accuracy: 12, "iris depth puts the eyes about an adult's spacing apart")
    }
}
#endif
