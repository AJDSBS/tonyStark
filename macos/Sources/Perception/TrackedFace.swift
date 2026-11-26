import Foundation

/// MediaPipe Face Landmarker indices used here. "Left" and "right" are the user's own, as in MediaPipe's
/// face mesh: the user's right eye appears on the left of the unmirrored sensor image.
public enum FaceLandmark {
    public static let count = 478
    public static let rightIrisCentre = 468
    /// The iris contour: the point toward the image's +x, then up, then -x, then down.
    public static let rightIrisContour = [469, 470, 471, 472]
    public static let leftIrisCentre = 473
    public static let leftIrisContour = [474, 475, 476, 477]
    public static let noseTip = 1
    /// The inner lips' centres, top and bottom, and the mouth corners, for how far the mouth is open.
    public static let upperLipInner = 13
    public static let lowerLipInner = 14
    public static let mouthCorners = [61, 291]
}

/// One face from the face tracker.
public struct TrackedFace: Equatable {
    /// Mirrored, normalized image coordinates like `TrackedHand.image`, in `FaceLandmark` order. Empty when the
    /// tracker returned a partial mesh.
    public let landmarks: [Point]
    /// MediaPipe's facial transformation matrix, row-major, mapping its canonical face model into its own camera
    /// space (x right in the sensor image, y up, z toward the viewer). Nil when the tracker did not provide one.
    public let transform: [Double]?

    public init(landmarks: [Point], transform: [Double]? = nil) {
        self.landmarks = landmarks
        self.transform = transform?.count == 16 ? transform : nil
    }

    public var hasIris: Bool { landmarks.count >= FaceLandmark.count }
}

/// One camera frame's face result, stamped like `HandFrame`.
public struct FaceFrame: Equatable {
    public let source: String
    /// Monotonic capture time in seconds, the same clock as `HandFrame.time`.
    public let time: Double
    public let width: Double
    public let height: Double
    public let faces: [TrackedFace]

    public init(source: String, time: Double, width: Double, height: Double, faces: [TrackedFace]) {
        self.source = source; self.time = time; self.width = width; self.height = height; self.faces = faces
    }
}
