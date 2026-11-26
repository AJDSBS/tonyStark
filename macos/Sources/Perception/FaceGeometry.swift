import Foundation

/// Where the user's eyes are and how their head is turned, in the camera frame of `CameraIntrinsics`.
public struct FaceEstimate: Equatable {
    public enum DepthSource: String, Equatable {
        /// Iris diameter alone, before the user's interocular distance has been learned.
        case iris
        /// Iris diameter and the learned interocular distance, weighted by how noisy each is.
        case irisAndInterocular
        /// The learned interocular distance alone, because the iris disagrees (glasses, glare, eyelids).
        case interocular
    }

    public var time: Double
    /// Iris centres in millimetres. "Left" and "right" are the user's own.
    public var leftEye: Point3D
    public var rightEye: Point3D
    /// Radians. Yaw is positive when the user turns toward their right, pitch when they look up,
    /// roll when the head tilts toward their right shoulder.
    public var yaw: Double
    public var pitch: Double
    public var roll: Double
    /// Mean iris diameter in sensor pixels.
    public var irisDiameterPixels: Double
    public var depthSource: DepthSource
    /// 0...1. Falls with head turn, a tiny or clipped face, iris readings that disagree with the eye spacing, and
    /// frame-to-frame jitter (the signature of low light and motion blur).
    public var confidence: Double
    /// Inner-lip gap over mouth width: about 0 with the mouth closed, 0.3 to 0.6 wide open. Nil when the lips are not resolved.
    public var mouthOpening: Double? = nil

    public var midpoint: Point3D {
        Point3D((leftEye.x + rightEye.x) / 2, (leftEye.y + rightEye.y) / 2, (leftEye.z + rightEye.z) / 2)
    }

    /// Millimetres from the camera to the point between the eyes.
    public var distance: Double { midpoint.distance(to: Point3D(0, 0, 0)) }
}

/// Turns face landmarks into eye positions and depth.
///
/// Depth comes from the iris: the visible iris is about 11.7 mm across in almost every adult (standard deviation
/// about 0.4 mm), so with a pinhole camera `depth = focal × 11.7 / diameter`. Iris landmarks jitter by a few
/// percent per frame, so the estimator also learns this user's interocular distance from many iris-scaled frames,
/// and then measures depth mainly from the eye spacing, which is several times less noisy. Per-user error that
/// remains (an iris that is not 11.7 mm, glasses that magnify the eyes, a wrong field of view) is a scale the
/// spatial calibration solves for.
public struct FaceGeometryEstimator {
    public static let irisDiameterMM = 11.7
    public var intrinsics: CameraIntrinsics
    /// Frames with the head turned less than this contribute to the learned eye spacing.
    public var learningYaw = 20 * Double.pi / 180
    public var learningSamples = 60
    private var spacingSamples: [Double] = []
    /// The user's learned interocular distance in millimetres, once enough frontal frames were seen.
    public private(set) var interocularMM: Double?
    private var lastDiameter: Double?
    private var lastTime = 0.0
    private var jitter = 0.0

    public init(intrinsics: CameraIntrinsics, interocularMM: Double? = nil) {
        self.intrinsics = intrinsics; self.interocularMM = interocularMM
    }

    public mutating func reset() { lastDiameter = nil; jitter = 0 }

    /// Head rotation as a facing direction, an up direction and a lateral axis (toward the user's left eye) in the
    /// camera frame, from MediaPipe's transform. MediaPipe's camera space has y up and z toward the viewer, so both flip.
    public static func axes(transform m: [Double]) -> (facing: Point3D, up: Point3D, lateral: Point3D) {
        func column(_ c: Int) -> Point3D { Point3D(m[c], -m[4 + c], -m[8 + c]) }
        func unit(_ p: Point3D) -> Point3D {
            let n = max(1e-9, sqrt(p.x * p.x + p.y * p.y + p.z * p.z))
            return Point3D(p.x / n, p.y / n, p.z / n)
        }
        let lateral = unit(column(0)), up = unit(column(1)), out = unit(column(2))
        return (out, up, lateral)
    }

    /// Yaw, pitch and roll from the head's facing and up directions in the camera frame. A face looking straight
    /// into the lens faces -z with its up along -y.
    public static func angles(facing f: Point3D, up u: Point3D) -> (yaw: Double, pitch: Double, roll: Double) {
        (atan2(-f.x, -f.z), atan2(-f.y, hypot(f.x, f.z)), atan2(-u.x, -u.y))
    }

    /// The depth of the eye midpoint that puts two eyes `interocularMM` apart on these two camera rays, the left one
    /// `interocularMM × lateralZ` deeper than the right. Exact for a turned head away from the optical axis, where
    /// dividing the spacing by the image separation is several percent off.
    static func midpointDepth(rayLeft l: Point3D, rayRight r: Point3D, interocularMM ipd: Double, lateralZ: Double) -> Double? {
        let delta = ipd * lateralZ
        let d = Point3D(l.x - r.x, l.y - r.y, l.z - r.z)
        let a = d.x * d.x + d.y * d.y + d.z * d.z
        let b = 2 * delta * (l.x * d.x + l.y * d.y + l.z * d.z)
        let c = delta * delta * (l.x * l.x + l.y * l.y + l.z * l.z) - ipd * ipd
        let discriminant = b * b - 4 * a * c
        guard a > 1e-12, discriminant >= 0 else { return nil }
        let right = (-b + sqrt(discriminant)) / (2 * a)
        return right > 0 ? right + delta / 2 : nil
    }

    public mutating func estimate(_ face: TrackedFace, at time: Double) -> FaceEstimate? {
        guard face.hasIris else { return nil }
        let camera = intrinsics
        func px(_ i: Int) -> Point { camera.sensorPixel(mirrored: face.landmarks[i]) }
        func diameter(_ contour: [Int]) -> Double {
            let a = px(contour[0]).distance(to: px(contour[2])), b = px(contour[1]).distance(to: px(contour[3]))
            return max(a, b)
        }
        let rightCentre = px(FaceLandmark.rightIrisCentre), leftCentre = px(FaceLandmark.leftIrisCentre)
        let dr = diameter(FaceLandmark.rightIrisContour), dl = diameter(FaceLandmark.leftIrisContour)
        guard [rightCentre.x, rightCentre.y, leftCentre.x, leftCentre.y, dr, dl].allSatisfy(\.isFinite), dr > 0.5, dl > 0.5 else { return nil }
        let eyeAgreement = min(dr, dl) / max(dr, dl)
        let d = eyeAgreement > 0.85 ? (dr + dl) / 2 : max(dr, dl)

        var yaw: Double, pitch = 0.0, roll = 0.0
        var lateral = Point3D(1, 0, 0)
        var poseConfidence = 1.0
        let spacingPx = leftCentre.distance(to: rightCentre)
        if let m = face.transform {
            let axes = Self.axes(transform: m)
            (yaw, pitch, roll) = Self.angles(facing: axes.facing, up: axes.up)
            lateral = axes.lateral
        } else {
            let nose = px(FaceLandmark.noseTip)
            let offset = (nose.x - (leftCentre.x + rightCentre.x) / 2) / max(1, spacingPx)
            yaw = atan(-offset / 0.32)
            lateral = Point3D(cos(yaw), 0, -sin(yaw))
            poseConfidence = 0.7
        }

        let rayL = intrinsics.ray(sensorPixel: leftCentre), rayR = intrinsics.ray(sensorPixel: rightCentre)
        let irisDepth = intrinsics.focalLength * Self.irisDiameterMM / d
        let separation = hypot(rayL.x - rayR.x, rayL.y - rayR.y)
        let inPlane = sqrt(max(0.05, 1 - lateral.z * lateral.z))
        var depth = irisDepth
        var source = FaceEstimate.DepthSource.iris
        var agreementPenalty = 1.0
        if let ipd = interocularMM, separation > 1e-6 {
            let spacingDepth = Self.midpointDepth(rayLeft: rayL, rayRight: rayR, interocularMM: ipd, lateralZ: lateral.z) ?? ipd * inPlane / separation
            let irisSigma = 0.45 / d, spacingSigma = 0.7 / max(1, spacingPx) + 0.02 * (1 - inPlane)
            if abs(log(irisDepth / spacingDepth)) > 0.12 {
                depth = spacingDepth; source = .interocular; agreementPenalty = 0.8
            } else {
                let wi = 1 / (irisSigma * irisSigma), ws = 1 / (spacingSigma * spacingSigma)
                depth = (irisDepth * wi + spacingDepth * ws) / (wi + ws); source = .irisAndInterocular
            }
        }
        if abs(yaw) < learningYaw, eyeAgreement > 0.85, separation > 1e-6 {
            var spacing = interocularMM ?? 63
            for _ in 0..<3 {
                let l = intrinsics.point(sensorPixel: leftCentre, depth: irisDepth + spacing / 2 * lateral.z)
                let r = intrinsics.point(sensorPixel: rightCentre, depth: irisDepth - spacing / 2 * lateral.z)
                spacing = sqrt(pow(l.x - r.x, 2) + pow(l.y - r.y, 2) + pow(l.z - r.z, 2))
            }
            spacingSamples.append(spacing)
            if spacingSamples.count > 301 { spacingSamples.removeFirst(spacingSamples.count - 301) }
            if spacingSamples.count >= learningSamples {
                let sorted = spacingSamples.sorted()
                interocularMM = sorted[sorted.count / 2]
            }
        }

        let half = (interocularMM ?? 63) / 2 * lateral.z
        let left = intrinsics.point(sensorPixel: leftCentre, depth: depth + half)
        let right = intrinsics.point(sensorPixel: rightCentre, depth: depth - half)

        if let previous = lastDiameter, time > lastTime, time - lastTime < 0.5 {
            let change = abs(log(d / previous))
            jitter += (change - jitter) * min(1, (time - lastTime) / 0.5)
        }
        lastDiameter = d; lastTime = time

        let turned = abs(yaw) * 180 / .pi
        var confidence = turned < 25 ? 1 : turned < 50 ? 1 - 0.7 * (turned - 25) / 25 : max(0, 0.3 * (70 - turned) / 20)
        confidence *= poseConfidence * agreementPenalty * min(1, d / 4)
        let ratio = d / max(1, spacingPx / inPlane)
        if ratio < 0.13 || ratio > 0.26 { confidence *= 0.6 }
        let margin = 0.03
        if [leftCentre, rightCentre].contains(where: { $0.x < margin * intrinsics.width || $0.x > (1 - margin) * intrinsics.width ||
                                                       $0.y < margin * intrinsics.height || $0.y > (1 - margin) * intrinsics.height }) { confidence *= 0.5 }
        if jitter > 0.08 { confidence *= max(0.3, 1 - (jitter - 0.08) * 5) }
        return FaceEstimate(time: time, leftEye: left, rightEye: right, yaw: yaw, pitch: pitch, roll: roll,
                            irisDiameterPixels: d, depthSource: source, confidence: min(1, max(0, confidence)),
                            mouthOpening: Self.mouthOpening(face, camera: camera))
    }

    static func mouthOpening(_ face: TrackedFace, camera: CameraIntrinsics) -> Double? {
        func px(_ i: Int) -> Point { camera.sensorPixel(mirrored: face.landmarks[i]) }
        let gap = px(FaceLandmark.upperLipInner).distance(to: px(FaceLandmark.lowerLipInner))
        let width = px(FaceLandmark.mouthCorners[0]).distance(to: px(FaceLandmark.mouthCorners[1]))
        guard gap.isFinite, width.isFinite, width > 2 else { return nil }
        return gap / width
    }
}
