import Foundation
import Perception

/// How folded each digit is, from 0 (straight) to 1 (fully curled), plus how far the
/// thumb has been brought to the index and middle fingertips. Poses are points in this
/// space, and a transition is a blend, so a gesture changes shape the way a hand does.
public struct HandPoseBlend: Equatable {
    public var thumb: Double
    public var index: Double
    public var middle: Double
    public var ring: Double
    public var little: Double
    public var pinch: Double

    public init(thumb: Double, index: Double, middle: Double, ring: Double, little: Double, pinch: Double = 0) {
        self.thumb = thumb; self.index = index; self.middle = middle
        self.ring = ring; self.little = little; self.pinch = pinch
    }

    public static let palm = HandPoseBlend(thumb: 0.05, index: 0, middle: 0, ring: 0, little: 0)
    public static let point = HandPoseBlend(thumb: 0.85, index: 0, middle: 1, ring: 1, little: 1)
    public static let twoFingers = HandPoseBlend(thumb: 0.85, index: 0, middle: 0, ring: 1, little: 1)
    public static let fist = HandPoseBlend(thumb: 0.9, index: 1, middle: 1, ring: 1, little: 1)
    public static let pinch = HandPoseBlend(thumb: 0.3, index: 0.4, middle: 0.4, ring: 1, little: 1, pinch: 1)
    /// A loose, half-closed hand that no gesture recognizes.
    public static let relaxed = HandPoseBlend(thumb: 0.5, index: 0.62, middle: 0.62, ring: 0.65, little: 0.68)

    public var digits: [Double] { [thumb, index, middle, ring, little] }

    public func mixed(with other: HandPoseBlend, _ u: Double) -> HandPoseBlend {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * u }
        return HandPoseBlend(thumb: mix(thumb, other.thumb), index: mix(index, other.index),
                             middle: mix(middle, other.middle), ring: mix(ring, other.ring),
                             little: mix(little, other.little), pinch: mix(pinch, other.pinch))
    }
}

/// Size and chirality of one simulated hand.
public struct HandShape: Equatable {
    /// 1 is an adult hand about 9.4 cm from wrist to middle knuckle.
    public var scale: Double
    public var handedness: Handedness
    /// The curl the fingers reach when the pose says "straight" and when it says "fully curled", for a hand that cannot
    /// do either completely (stiff joints, arthritis). A typical hand is 0 and 1.
    public var minCurl: Double
    public var maxCurl: Double
    public init(scale: Double = 1, handedness: Handedness = .right, minCurl: Double = 0, maxCurl: Double = 1) {
        self.scale = scale; self.handedness = handedness; self.minCurl = minCurl; self.maxCurl = maxCurl
    }
}

/// How far a person's fingers can straighten and curl, as the curl values of the hand model.
public struct HandFlexibility: Equatable {
    public var straightest: Double
    public var tightest: Double
    public init(straightest: Double, tightest: Double) { self.straightest = straightest; self.tightest = tightest }
    public static let typical = HandFlexibility(straightest: 0, tightest: 1)
    /// Fingers that stop short of straight and short of a fist.
    public static let stiff = HandFlexibility(straightest: 0.25, tightest: 0.6)
}

/// Pinhole camera that views the hand. Image coordinates are mirrored and normalized
/// to 0...1, like the tracker's output.
public struct SimulatedCamera: Equatable {
    public var aspectRatio: Double
    /// Focal length as a fraction of image width; 0.8 is about a 64° horizontal view.
    public var focal: Double
    public init(aspectRatio: Double = 4.0 / 3.0, focal: Double = 0.8) { self.aspectRatio = aspectRatio; self.focal = focal }
}

/// A 21-landmark hand built from bone lengths and joint angles. The model frame has x to
/// the viewer's right, y toward the fingertips and z toward the camera, with the palm
/// facing the camera, in meters.
public enum HandModel {
    private struct Finger {
        let x: Double, y: Double
        let bones: [Double]
    }
    private static let fingers = [
        Finger(x: -0.028, y: 0.090, bones: [0.044, 0.026, 0.020]),
        Finger(x: -0.006, y: 0.094, bones: [0.048, 0.030, 0.021]),
        Finger(x: 0.016, y: 0.089, bones: [0.044, 0.028, 0.020]),
        Finger(x: 0.036, y: 0.080, bones: [0.034, 0.020, 0.018])
    ]
    private static let flex = [85.0, 100.0, 70.0].map { $0 * Double.pi / 180 }
    private static let thumbBase = Point3D(-0.020, 0.012, 0)
    private static let thumbOpen = Point3D(-0.078, 0.062, 0.012)
    private static let thumbTucked = Point3D(-0.012, 0.075, 0.035)

    /// Landmarks in the model frame, wrist at the origin, in `TrackedHand.jointNames` order.
    public static func landmarks(_ blend: HandPoseBlend, shape: HandShape = HandShape()) -> [Point3D] {
        var points: [Point3D] = [Point3D(0, 0, 0), thumbBase]
        var fingerPoints: [[Point3D]] = []
        for (index, finger) in fingers.enumerated() {
            let curl = shape.minCurl + (shape.maxCurl - shape.minCurl) * min(1, max(0, blend.digits[index + 1]))
            var angle = 0.0
            var y = finger.y, z = 0.0
            var chain = [Point3D(finger.x, y, z)]
            for (bone, length) in finger.bones.enumerated() {
                angle += flex[bone] * curl
                y += length * cos(angle); z += length * sin(angle)
                chain.append(Point3D(finger.x, y, z))
            }
            fingerPoints.append(chain)
        }
        let pinchTarget = Point3D((fingerPoints[0][3].x + fingerPoints[1][3].x) / 2,
                                  (fingerPoints[0][3].y + fingerPoints[1][3].y) / 2,
                                  (fingerPoints[0][3].z + fingerPoints[1][3].z) / 2)
        func mix(_ a: Point3D, _ b: Point3D, _ u: Double) -> Point3D {
            Point3D(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, a.z + (b.z - a.z) * u)
        }
        let free = mix(thumbOpen, thumbTucked, min(1, max(0, blend.thumb)))
        let thumbTip = mix(free, pinchTarget, min(1, max(0, blend.pinch)))
        points.append(Point3D(thumbBase.x + (thumbTip.x - thumbBase.x) * 0.45, thumbBase.y + (thumbTip.y - thumbBase.y) * 0.45,
                              thumbBase.z + (thumbTip.z - thumbBase.z) * 0.45 + 0.006))
        points.append(Point3D(thumbBase.x + (thumbTip.x - thumbBase.x) * 0.75, thumbBase.y + (thumbTip.y - thumbBase.y) * 0.75,
                              thumbBase.z + (thumbTip.z - thumbBase.z) * 0.75 + 0.004))
        points.append(thumbTip)
        for chain in fingerPoints { points.append(contentsOf: chain) }
        let mirror = shape.handedness == .left ? -1.0 : 1.0
        return points.map { Point3D($0.x * mirror * shape.scale, $0.y * shape.scale, $0.z * shape.scale) }
    }

    /// Rotates by roll about the viewing axis, then yaw about the finger axis, then pitch
    /// about the horizontal axis. Angles in radians.
    public static func rotated(_ points: [Point3D], roll: Double, yaw: Double, pitch: Double) -> [Point3D] {
        let (sr, cr) = (sin(roll), cos(roll)), (sy, cy) = (sin(yaw), cos(yaw)), (sp, cp) = (sin(pitch), cos(pitch))
        return points.map { p in
            let y1 = p.y * cp - p.z * sp, z1 = p.y * sp + p.z * cp
            let x2 = p.x * cy + z1 * sy, z2 = -p.x * sy + z1 * cy
            return Point3D(x2 * cr - y1 * sr, x2 * sr + y1 * cr, z2)
        }
    }

    /// Projects model landmarks into the camera. `anchor` is where the middle of the palm
    /// (halfway between wrist and middle knuckle) lands in the image and `distance` is the
    /// meters from the camera to that point. World landmarks are hand-centered, in the tracker's
    /// convention of y down and z away from the camera.
    public static func project(_ points: [Point3D], anchor: Point, distance: Double, camera: SimulatedCamera,
                               handedness: Handedness) -> TrackedHand {
        func screen(_ p: Point3D) -> Point {
            let depth = max(0.05, distance - p.z)
            return Point(camera.focal * p.x / depth, -camera.focal * camera.aspectRatio * p.y / depth)
        }
        let middle = points[9]
        let centre = Point3D((points[0].x + middle.x) / 2, (points[0].y + middle.y) / 2, (points[0].z + middle.z) / 2)
        let reference = screen(centre)
        var image: [String: Point] = [:], world: [String: Point3D] = [:]
        for (name, p) in zip(TrackedHand.jointNames, points) {
            let s = screen(p)
            let q = Point(anchor.x + s.x - reference.x, anchor.y + s.y - reference.y)
            if (-0.1...1.1).contains(q.x), (-0.1...1.1).contains(q.y) { image[name] = q }
            world[name] = Point3D(p.x - centre.x, -(p.y - centre.y), -(p.z - centre.z))
        }
        return TrackedHand(image: image, world: world, handedness: handedness)
    }
}
