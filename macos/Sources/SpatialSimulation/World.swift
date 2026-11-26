import Foundation
import Perception
import Simulation
import Spatial

/// A screen as it really is: its true pose in the world frame (the camera frame before any camera bump), its place
/// on the desktop, and what it reports about its size.
public struct TrueScreen {
    public var displayID: UInt32
    public var plane: ScreenPlane
    public var bounds: DesktopRect
    /// What `CGDisplayScreenSize` would report, in millimetres, or nil for none.
    public var reportedMM: (width: Double, height: Double)?

    public init(displayID: UInt32, plane: ScreenPlane, bounds: DesktopRect, reportedMM: (width: Double, height: Double)?) {
        self.displayID = displayID; self.plane = plane; self.bounds = bounds; self.reportedMM = reportedMM
    }

    public var millimetresPerPoint: Double { plane.widthMM / bounds.width }

    /// A screen whose image area is `widthMM` across, with its centre at `centre`, facing `towards`, its top edge
    /// level (no roll), and `pixels` in points.
    public static func facing(_ towards: Vec3, id: UInt32, centre: Vec3, widthMM: Double, heightMM: Double,
                              bounds: DesktopRect, reported: Bool = true) -> TrueScreen {
        let facing = (towards - centre).normalized
        let inward = -facing
        let worldUp = Vec3(0, -1, 0)
        let right = worldUp.cross(inward).normalized * -1
        let down = inward.cross(right).normalized
        let plane = ScreenPlane(centre: centre, right: right, down: down, widthMM: widthMM, heightMM: heightMM)
        return TrueScreen(displayID: id, plane: plane, bounds: bounds, reportedMM: reported ? (widthMM, heightMM) : nil)
    }
}

/// One simulated person: the things about their body that the trackers cannot know.
public struct TrueUser {
    public var irisMM: Double
    /// Magnification of the eyes through glasses; 1 without.
    public var glasses: Double
    public var interocularMM: Double
    /// MediaPipe reports world landmarks for an average hand; this hand is this many times larger.
    public var handScale: Double
    /// 0 sights with the left eye, 1 with the right.
    public var sightingBlend: Double
    /// Millimetres from the sighting eye to the extended fingertip; a near screen gets at most 60 % of its distance.
    public var reach: Double

    public func reach(toward distance: Double) -> Double { min(reach, 0.6 * distance) }

    /// Drawn from adult population spreads: iris 11.7 ± 0.45 mm, interocular 63 ± 3.5 mm, hand size ± 8 %, a quarter
    /// wearing glasses that shrink (myopia) or enlarge (hyperopia) the eyes, and sighting mostly with one eye.
    public static func random(_ random: inout SeededRandom) -> TrueUser {
        let iris = min(12.6, max(10.8, 11.7 + 0.45 * random.gaussian()))
        let glassesRoll = random.uniform()
        let glasses = glassesRoll < 0.2 ? random.uniform(0.88, 0.96) : glassesRoll < 0.25 ? random.uniform(1.04, 1.1) : 1
        let eyeRoll = random.uniform()
        let blend = eyeRoll < 0.6 ? random.uniform(0.75, 1) : eyeRoll < 0.9 ? random.uniform(0, 0.25) : random.uniform(0.35, 0.65)
        return TrueUser(irisMM: iris, glasses: glasses, interocularMM: min(72, max(54, 63 + 3.5 * random.gaussian())),
                        handScale: min(1.2, max(0.8, 1 + 0.08 * random.gaussian())), sightingBlend: blend,
                        reach: random.uniform(450, 600))
    }
}

/// The head: where the point between the eyes is and how it is turned (radians, positive yaw toward the user's right,
/// positive pitch up).
public struct HeadPose {
    public var midpoint: Vec3
    public var yaw: Double
    public var pitch: Double

    public init(midpoint: Vec3, yaw: Double = 0, pitch: Double = 0) { self.midpoint = midpoint; self.yaw = yaw; self.pitch = pitch }

    /// The unit axis toward the user's left eye in the camera frame.
    public var lateral: Vec3 { Vec3(cos(yaw), 0, -sin(yaw)) }
    /// Where the face points: toward the camera (-z) when straight.
    public var facing: Vec3 { Vec3(-sin(yaw) * cos(pitch), -sin(pitch), -cos(yaw) * cos(pitch)) }
    public var up: Vec3 { facing.cross(lateral).normalized }

    public func eyes(_ user: TrueUser) -> (left: Vec3, right: Vec3) {
        (midpoint + lateral * (user.interocularMM / 2), midpoint - lateral * (user.interocularMM / 2))
    }

    public func sightingPoint(_ user: TrueUser) -> Vec3 {
        let e = eyes(user)
        return Vec3.mix(e.left, e.right, user.sightingBlend)
    }
}

/// How wrong the face tracker is. Every term is something MediaPipe's face landmarker does on real video; the
/// magnitudes are estimates, not fits to recordings (see Benchmarks/README.md).
public struct FaceNoise {
    /// Per-frame error of each iris centre and of each iris contour point, in pixels of a 640 × 480 frame.
    public var centrePixels: Double
    public var contourPixels: Double
    /// A slow, shared bias on the iris radius (expression, eyelids, lighting), pixels, and its time constant.
    public var radiusBiasPixels: Double
    public var radiusBiasTau: Double
    /// Error of the head pose from the transformation matrix, radians.
    public var poseRadians: Double
    /// Chance a face frame finds no face, and chance an iris fit is badly wrong (radius off by up to ±40 %).
    public var missRate: Double
    public var outlierRate: Double
    /// Occlusions (a hand over the face, turning away) per second, each lasting 0.2 to 0.8 seconds.
    public var occlusionRate: Double

    public static let typical = FaceNoise(centrePixels: 0.5, contourPixels: 0.35, radiusBiasPixels: 0.15, radiusBiasTau: 3,
                                          poseRadians: 1.5 * .pi / 180, missRate: 0.02, outlierRate: 0.01, occlusionRate: 1.0 / 30)
}

/// Synthesizes tracker output from the true world.
public struct Sensor {
    public var trueIntrinsics: CameraIntrinsics
    public var face: FaceNoise
    public var hand: NoiseModel
    /// Rotation of the camera since calibration: world points are seen through its transpose.
    public var bump = Mat3.identity
    private var radiusBias: OrnsteinUhlenbeck
    private var random: SeededRandom

    public init(trueIntrinsics: CameraIntrinsics, face: FaceNoise = .typical, hand: NoiseModel = .typical, random: SeededRandom) {
        self.trueIntrinsics = trueIntrinsics; self.face = face; self.hand = hand; self.random = random
        var r = random.forked("bias")
        radiusBias = OrnsteinUhlenbeck(sigma: face.radiusBiasPixels, tau: face.radiusBiasTau, random: &r)
    }

    private func toCamera(_ p: Vec3) -> Vec3 { bump.transposed * p }

    private func pixel(_ p: Vec3) -> Point? {
        guard let q = trueIntrinsics.project(Point3D(p.x, p.y, p.z)) else { return nil }
        return q
    }

    /// The face tracker's output for one frame, or nil when it finds no face.
    public mutating func observeFace(head: HeadPose, user: TrueUser, dt: Double) -> TrackedFace? {
        radiusBias.advance(by: dt, random: &random)
        guard !random.chance(face.missRate) else { return nil }
        let eyes = head.eyes(user)
        let left = toCamera(eyes.left), right = toCamera(eyes.right)
        guard left.z > 100, right.z > 100, let pl = pixel(left), let pr = pixel(right) else { return nil }
        let width = trueIntrinsics.width, height = trueIntrinsics.height
        let inside = { (p: Point) in p.x >= 0 && p.x < width && p.y >= 0 && p.y < height }
        guard inside(pl), inside(pr) else { return nil }
        let facing = bump.transposed * head.facing
        let up = bump.transposed * head.up
        var points = [Point](repeating: Point(0.5, 0.5), count: FaceLandmark.count)
        let outlier = random.chance(face.outlierRate) ? random.uniform(0.6, 1.4) : 1
        func iris(_ centre: Vec3, _ pixelCentre: Point, centreIndex: Int, contour: [Int]) {
            let radius = trueIntrinsics.focalLength * user.irisMM * user.glasses / 2 / centre.z * outlier + radiusBias.value
            let view = (centre * -1).normalized
            let horizontal = max(0.2, sqrt(max(0, 1 - pow(facing.x * 0 + view.cross(Vec3(0, 1, 0)).normalized.dot(facing), 2))))
            let vertical = max(0.2, sqrt(max(0, 1 - pow(Vec3(0, 1, 0).dot(facing), 2))))
            let c = Point(pixelCentre.x + face.centrePixels * random.gaussian(), pixelCentre.y + face.centrePixels * random.gaussian())
            points[centreIndex] = trueIntrinsics.mirrored(sensorPixel: c)
            let offsets = [Point(radius * horizontal, 0), Point(0, -radius * vertical), Point(-radius * horizontal, 0), Point(0, radius * vertical)]
            for (index, offset) in zip(contour, offsets) {
                let p = Point(c.x + offset.x + face.contourPixels * random.gaussian(), c.y + offset.y + face.contourPixels * random.gaussian())
                points[index] = trueIntrinsics.mirrored(sensorPixel: p)
            }
        }
        iris(right, pr, centreIndex: FaceLandmark.rightIrisCentre, contour: FaceLandmark.rightIrisContour)
        iris(left, pl, centreIndex: FaceLandmark.leftIrisCentre, contour: FaceLandmark.leftIrisContour)
        let noisy = Mat3.rotation(Vec3(random.gaussian(), random.gaussian(), random.gaussian()) * face.poseRadians)
        let columns = [noisy * (bump.transposed * head.lateral), noisy * up, noisy * facing].map { Vec3($0.x, -$0.y, -$0.z) }
        let transform = [columns[0].x, columns[1].x, columns[2].x, 0,
                         columns[0].y, columns[1].y, columns[2].y, 0,
                         columns[0].z, columns[1].z, columns[2].z, 0,
                         0, 0, 0, 1]
        return TrackedFace(landmarks: points, transform: transform)
    }

    /// The hand tracker's output for a hand in `pose` (pointing by default) whose index fingertip is at `tip` and points along
    /// `direction`, or nil when it is dropped or out of view.
    public mutating func observeHand(tip: Vec3, direction: Vec3, user: TrueUser, pose: HandPoseBlend = .point) -> TrackedHand? {
        guard !random.chance(hand.dropRate + hand.missRate) else { return nil }
        let model = HandModel.landmarks(pose, shape: HandShape(scale: user.handScale, handedness: .right))
        let y = direction.normalized
        let z = (Vec3(0, 1, 0) - y * y.dot(Vec3(0, 1, 0))).normalized
        let x = y.cross(z)
        let modelTip = Vec3(model[8])
        let world = model.map { p -> Vec3 in
            let d = Vec3(p) * 1000 - modelTip * 1000
            return tip + x * d.x + y * d.y + z * d.z
        }.map(toCamera)
        let centre = (world[0] + world[9]) / 2
        let common = sqrt(hand.commonModeFraction), own = sqrt(1 - hand.commonModeFraction)
        let shift = Point(common * hand.landmarkJitterPixels * random.gaussian(), common * hand.landmarkJitterPixels * random.gaussian())
        let tipOutlier = random.chance(0.005)
        var image: [String: Point] = [:], worldOut: [String: Point3D] = [:]
        for (name, p) in zip(TrackedHand.jointNames, world) {
            guard p.z > 60, var q = pixel(p) else { return nil }
            q = Point(q.x + shift.x + own * hand.landmarkJitterPixels * random.gaussian(),
                      q.y + shift.y + own * hand.landmarkJitterPixels * random.gaussian())
            if tipOutlier, name == "indexTip" { q = Point(q.x + 8 * random.gaussian(), q.y + 8 * random.gaussian()) }
            guard q.x >= 0, q.x < trueIntrinsics.width, q.y >= 0, q.y < trueIntrinsics.height else { return nil }
            image[name] = trueIntrinsics.mirrored(sensorPixel: q)
            let w = (p - centre) / user.handScale / 1000
            let s = hand.worldJitterMeters
            worldOut[name] = Point3D(w.x + s * random.gaussian(), w.y + s * random.gaussian(), w.z + s * random.gaussian())
        }
        return TrackedHand(image: image, world: worldOut, handedness: .right)
    }
}
