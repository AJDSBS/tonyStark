import Foundation
import Gestures
import Perception

/// One captured pointing sample: the user pointed at `target` on a display while the face and hand were tracked.
/// Positions are raw (user scales of 1) in the camera frame, averaged over the capture's hold.
public struct CalibrationSample: Codable, Equatable {
    public var displayID: UInt32
    /// Normalized position of the target on the display (0...1 from the top-left).
    public var target: Point
    public var leftEye: Vec3
    public var rightEye: Vec3
    public var fingertip: Vec3
    /// The fingertip's mirrored, normalized image position, for the 2D fallback mapping.
    public var fingertipImage: Point
    /// Which seat the sample was taken from: 0 for the normal one, 1 after the user moved their head aside.
    public var seat: Int

    public init(displayID: UInt32, target: Point, leftEye: Vec3, rightEye: Vec3, fingertip: Vec3, fingertipImage: Point, seat: Int) {
        self.displayID = displayID; self.target = target; self.leftEye = leftEye; self.rightEye = rightEye
        self.fingertip = fingertip; self.fingertipImage = fingertipImage; self.seat = seat
    }
}

/// Where the camera sits on a screen, when it is attached to one: a laptop's built-in camera, or a webcam clipped to
/// a monitor or TV, looking the way the screen faces. It pins that screen's position and turn, leaving only its tilt
/// (a laptop lid's angle, a webcam's nod) to calibration, which anchors the depth of everything else.
public struct CameraMount: Equatable, Sendable {
    public enum Edge: String, Equatable, Sendable { case top, bottom }
    public var edge: Edge
    /// From the camera's lens to the middle of that edge of the image area.
    public var offsetMM: Double
    /// How sure the offset is.
    public var toleranceMM: Double
    /// How far, in degrees, the camera may be tilted up or down against the screen: none for a camera built into the
    /// bezel, some for a webcam clipped on top and angled toward the user.
    public var tiltToleranceDegrees: Double

    public init(edge: Edge, offsetMM: Double, toleranceMM: Double, tiltToleranceDegrees: Double) {
        self.edge = edge; self.offsetMM = offsetMM; self.toleranceMM = toleranceMM; self.tiltToleranceDegrees = tiltToleranceDegrees
    }

    /// A Mac's built-in camera, in the bezel above the display.
    public static let builtIn = CameraMount(edge: .top, offsetMM: 10, toleranceMM: 8, tiltToleranceDegrees: 3)
    /// A webcam clipped to the top of a monitor or TV.
    public static let clippedOnTop = CameraMount(edge: .top, offsetMM: 25, toleranceMM: 25, tiltToleranceDegrees: 15)
}

/// A display to calibrate: where it is on the desktop, what is known about its size, and whether the camera is on it.
public struct CalibrationScreen: Equatable, Sendable {
    public var displayID: UInt32
    public var bounds: DesktopRect
    public var size: PhysicalSize
    public var cameraMount: CameraMount?

    public init(displayID: UInt32, bounds: DesktopRect, size: PhysicalSize, cameraMount: CameraMount? = nil) {
        self.displayID = displayID; self.bounds = bounds; self.size = size; self.cameraMount = cameraMount
    }
}

public enum CalibrationFailure: Error, Equatable {
    /// A display needs at least four samples, three of them not in a line.
    case notEnoughSamples(displayID: UInt32)
    /// A screen of unknown size needs samples from two seats at least `ScreenCalibrationSolver.minimumParallax` apart.
    case needsSecondSeat
    case didNotConverge
    /// The samples do not fit any screen pose well enough: pointing was inconsistent or tracking was poor.
    case residualTooLarge(degrees: Double)
    /// The solved screen faces away from the user, which means the input is inconsistent.
    case implausibleGeometry(displayID: UInt32)
    /// The fit only works by placing the eye or the hand far from where the trackers put them (a scale beyond
    /// `ScreenCalibrationSolver.maximumScaleLog`), which is how scattered pointing gets absorbed.
    case implausibleUserScale
}

public struct CalibrationSolution: Equatable {
    public var model: SpatialModel
    /// Each sample's pointing residual in degrees, in input order.
    public var residualDegrees: [Double]
    /// Indices of samples rejected as outliers.
    public var rejected: [Int]
    public var iterations: Int
}

/// Solves screen poses in the camera frame, and the user's eye scale, hand scale and sighting eye, from pointing
/// samples: nonlinear least squares (Levenberg-Marquardt) on the angle between where each sample's eye-to-fingertip
/// ray points and where its target is, with robust reweighting and outlier rejection.
///
/// A ray from one eye position fixes directions but not distances, so the depth of a screen comes from either its
/// known physical size (a prior whose strength depends on where the size came from) or from parallax between two
/// seats. A screen with no trustworthy size needs the second seat. Weak priors keep the problem well posed with few
/// samples: screens are upright or in portrait (no roll in between), screens without the camera face roughly toward
/// where the user sat (within about 25 degrees), and a screen that carries the camera sits where its `CameraMount` says.
public enum ScreenCalibrationSolver {
    /// Millimetres the sighting point must move between seats to triangulate a screen of unknown size.
    public static let minimumParallax = 100.0
    /// Samples further than this from the robust fit, in degrees, are outliers (and at least three robust spreads).
    public static let outlierFloorDegrees = 2.0
    public static let maximumResidualDegrees = 2.5
    /// Largest plausible |log| of the eye, depth and hand scales: an unknown field of view (60° to 75°), iris size and
    /// glasses move eye depth by up to about 20 %, hand size by up to about 25 %.
    public static let maximumScaleLog = (eye: 0.3, depth: 0.3, hand: 0.4)
    static let observationSigma = 0.6 * Double.pi / 180

    static func sizePrior(_ source: PhysicalSizeSource) -> Double {
        switch source {
        case .reported, .calibrated: return 0.03
        case .userEntered: return 0.1
        case .assumedDensity: return 0.6
        }
    }

    public static func solve(screens: [CalibrationScreen], samples: [CalibrationSample], cameraID: String,
                             intrinsics: CameraIntrinsics, interocularMM: Double? = nil) -> Result<CalibrationSolution, CalibrationFailure> {
        for screen in screens {
            let own = samples.filter { $0.displayID == screen.displayID }
            let distinct = Set(own.map { "\(Int($0.target.x * 100)),\(Int($0.target.y * 100))" })
            guard own.count >= 4, distinct.count >= 3 else { return .failure(.notEnoughSamples(displayID: screen.displayID)) }
        }
        let eyes = samples.map { Vec3.mix($0.leftEye, $0.rightEye, 0.5) }
        let seats = Dictionary(grouping: zip(samples.map(\.seat), eyes), by: \.0).mapValues { group in
            group.map(\.1).reduce(Vec3.zero, +) / Double(group.count)
        }
        let parallax = seats.values.flatMap { a in seats.values.map { a.distance(to: $0) } }.max() ?? 0
        if parallax < minimumParallax, screens.contains(where: { sizePrior($0.size.source) > 0.2 }) {
            return .failure(.needsSecondSeat)
        }

        let initial = UserGeometry.uncalibrated
        var planes: [ScreenPlane] = []
        for screen in screens {
            guard let plane = initialPlane(screen, samples: samples.filter { $0.displayID == screen.displayID }, user: initial) else {
                return .failure(.implausibleGeometry(displayID: screen.displayID))
            }
            planes.append(plane)
        }

        let count = samples.count
        var weights = [Double](repeating: 1, count: count)
        var active = [Bool](repeating: true, count: count)
        var parameters = [Double](repeating: 0, count: 7 * screens.count + 4)
        parameters[7 * screens.count + 2] = 0.5
        var iterations = 0
        func unpack(_ p: [Double]) -> ([ScreenPlane], UserGeometry) {
            let user = UserGeometry(eyeScale: exp(p[7 * screens.count]), handScale: exp(p[7 * screens.count + 1]),
                                    sightingBlend: p[7 * screens.count + 2], depthScale: exp(p[7 * screens.count + 3]))
            let solved = planes.enumerated().map { index, base -> ScreenPlane in
                let o = 7 * index
                let scale = exp(p[o + 6])
                return ScreenPlane(centre: base.centre + Vec3(p[o + 3], p[o + 4], p[o + 5]) * 10,
                                   rotation: base.rotation * Mat3.rotation(Vec3(p[o], p[o + 1], p[o + 2])),
                                   widthMM: base.widthMM * scale, heightMM: base.heightMM * scale)
            }
            return (solved, user)
        }
        let screenIndex = Dictionary(uniqueKeysWithValues: screens.enumerated().map { ($1.displayID, $0) })
        let seatEye = seats[0]
        func angularError(_ sample: CalibrationSample, planes: [ScreenPlane], user: UserGeometry) -> Vec3 {
            let o = user.sightingPoint(left: sample.leftEye, right: sample.rightEye)
            let pointing = (user.fingertip(sample.fingertip) - o).normalized
            let target = planes[screenIndex[sample.displayID]!].point(s: sample.target.x, t: sample.target.y)
            return (target - o).normalized - pointing
        }
        func residuals(_ p: [Double]) -> [Double] {
            let (solved, user) = unpack(p)
            var out: [Double] = []
            out.reserveCapacity(3 * count + screens.count + 3)
            for (i, sample) in samples.enumerated() where active[i] {
                let e = angularError(sample, planes: solved, user: user) * sqrt(weights[i])
                out += [e.x, e.y, e.z]
            }
            let sigma = observationSigma
            let level = sin(3 * Double.pi / 180)
            for (index, screen) in screens.enumerated() {
                out.append(p[7 * index + 6] / sizePrior(screen.size.source) * sigma)
                let plane = solved[index]
                out.append(plane.right.y * hypot(plane.right.x, plane.right.z) / level * sigma)
                if let eye = seatEye, screen.cameraMount == nil {
                    out.append(plane.facing.angle(to: eye - plane.centre) / (25 * Double.pi / 180) * sigma)
                }
                if let mount = screen.cameraMount {
                    let edge = mount.edge == .top ? plane.point(s: 0.5, t: 0) - plane.down * mount.offsetMM
                        : plane.point(s: 0.5, t: 1) + plane.down * mount.offsetMM
                    out += [edge.x, edge.y, edge.z].map { $0 / mount.toleranceMM * sigma }
                    out.append(plane.facing.x / level * sigma)
                    out.append(plane.facing.y / sin(mount.tiltToleranceDegrees * Double.pi / 180) * sigma)
                }
            }
            out.append(p[7 * screens.count] / 0.08 * sigma)
            out.append(p[7 * screens.count + 1] / 0.12 * sigma)
            out.append((p[7 * screens.count + 2] - 0.5) / 0.6 * sigma)
            out.append(p[7 * screens.count + 3] / 0.08 * sigma)
            return out
        }
        func errorsDegrees(_ p: [Double]) -> [Double] {
            let (solved, user) = unpack(p)
            return samples.map { angularError($0, planes: solved, user: user).length * 180 / .pi }
        }

        var result = LevenbergMarquardt.minimize(parameters, residuals: residuals)
        iterations += result.iterations
        let c = 1.5 * Double.pi / 180
        for _ in 0..<4 {
            let (solved, user) = unpack(result.parameters)
            weights = samples.map { sample in
                let e = angularError(sample, planes: solved, user: user).length
                return 1 / (1 + (e / c) * (e / c))
            }
            result = LevenbergMarquardt.minimize(result.parameters, residuals: residuals)
            iterations += result.iterations
        }
        let robust = errorsDegrees(result.parameters)
        let spread = 1.4826 * (LinearAlgebra.median(robust.map { abs($0 - (LinearAlgebra.median(robust) ?? 0)) }) ?? 0)
        let limit = max(outlierFloorDegrees, (LinearAlgebra.median(robust) ?? 0) + 3 * spread)
        let ranked = robust.enumerated().filter { $0.element > limit }.sorted { $0.element > $1.element }.map(\.offset)
        var rejected: [Int] = []
        for index in ranked where rejected.count < count * 3 / 10 {
            let display = samples[index].displayID
            let remaining = samples.indices.filter { $0 != index && !rejected.contains($0) && samples[$0].displayID == display }
            if remaining.count >= 4 { rejected.append(index) }
        }
        for index in rejected { active[index] = false }
        weights = [Double](repeating: 1, count: count)
        result = LevenbergMarquardt.minimize(result.parameters, residuals: residuals)
        iterations += result.iterations

        let final = errorsDegrees(result.parameters)
        let inliers = final.enumerated().filter { !rejected.contains($0.offset) }.map(\.element)
        let rms = sqrt(inliers.reduce(0) { $0 + $1 * $1 } / Double(max(1, inliers.count)))
        guard result.parameters.allSatisfy(\.isFinite) else { return .failure(.didNotConverge) }
        guard rms <= maximumResidualDegrees else { return .failure(.residualTooLarge(degrees: rms)) }
        let (solved, user) = unpack(result.parameters)
        guard abs(log(user.eyeScale)) <= maximumScaleLog.eye, abs(log(user.depthScale)) <= maximumScaleLog.depth,
              abs(log(user.handScale)) <= maximumScaleLog.hand else { return .failure(.implausibleUserScale) }
        let firstSeat = samples.filter { $0.seat == 0 }
        let calibrationEye = firstSeat.isEmpty ? Vec3.zero
            : firstSeat.map { user.sightingPoint(left: $0.leftEye, right: $0.rightEye) }.reduce(Vec3.zero, +) / Double(firstSeat.count)
        var calibrated: [CalibratedScreen] = []
        for (screen, plane) in zip(screens, solved) {
            guard plane.isInFront(calibrationEye) else { return .failure(.implausibleGeometry(displayID: screen.displayID)) }
            calibrated.append(CalibratedScreen(displayID: screen.displayID, bounds: screen.bounds, plane: plane, reportedSize: screen.size,
                                               fallback: fallbackMapping(samples: samples.enumerated().filter {
                                                   $0.element.displayID == screen.displayID && $0.element.seat == 0 && !rejected.contains($0.offset)
                                               }.map(\.element))))
        }
        let model = SpatialModel(cameraID: cameraID, intrinsics: intrinsics, screens: calibrated, user: user,
                                 calibrationEye: calibrationEye, interocularMM: interocularMM, residualDegrees: rms)
        return .success(CalibrationSolution(model: model, residualDegrees: final, rejected: rejected.sorted(), iterations: iterations))
    }

    /// A first guess for one screen from its samples: place each target at a common distance along its ray, with the
    /// distance chosen so the targets' spread matches the screen's size, then fit the plane's axes to those points.
    static func initialPlane(_ screen: CalibrationScreen, samples: [CalibrationSample], user: UserGeometry) -> ScreenPlane? {
        let w = screen.size.widthMM, h = screen.size.heightMM
        if let mount = screen.cameraMount, let eye = samples.first.map({ user.sightingPoint(left: $0.leftEye, right: $0.rightEye) }) {
            let down = Vec3(0, 1, 0), right = Vec3(-1, 0, 0)
            let centre = mount.edge == .top ? down * (mount.offsetMM + h / 2) : down * -(mount.offsetMM + h / 2)
            let plane = ScreenPlane(centre: centre, right: right, down: down, widthMM: w, heightMM: h)
            if plane.isInFront(eye) { return plane }
        }
        let rays = samples.map { s -> (Vec3, Vec3, Point) in
            let o = user.sightingPoint(left: s.leftEye, right: s.rightEye)
            return (o, (user.fingertip(s.fingertip) - o).normalized, s.target)
        }
        var distances: [Double] = []
        for i in rays.indices {
            for j in rays.indices where j > i {
                let physical = hypot((rays[i].2.x - rays[j].2.x) * w, (rays[i].2.y - rays[j].2.y) * h)
                let angle = rays[i].1.angle(to: rays[j].1)
                guard physical > 0.2 * min(w, h), angle > 0.002 else { continue }
                distances.append(physical / (2 * tan(angle / 2)))
            }
        }
        guard let distance = LinearAlgebra.median(distances) else { return nil }
        var normal = [Double](repeating: 0, count: 9)
        var rhs = [[Double]](repeating: [0, 0, 0], count: 3)
        for (o, d, target) in rays {
            let p = o + d * distance
            let basis = [1.0, (target.x - 0.5) * w, (target.y - 0.5) * h]
            for a in 0..<3 { for b in 0..<3 { normal[a * 3 + b] += basis[a] * basis[b] } }
            for a in 0..<3 { rhs[0][a] += basis[a] * p.x; rhs[1][a] += basis[a] * p.y; rhs[2][a] += basis[a] * p.z }
        }
        guard let x = LinearAlgebra.solveSPD(normal, rhs[0], n: 3), let y = LinearAlgebra.solveSPD(normal, rhs[1], n: 3),
              let z = LinearAlgebra.solveSPD(normal, rhs[2], n: 3) else { return nil }
        let plane = ScreenPlane(centre: Vec3(x[0], y[0], z[0]), right: Vec3(x[1], y[1], z[1]), down: Vec3(x[2], y[2], z[2]),
                                widthMM: w, heightMM: h)
        guard plane.right.finite, plane.down.finite, let eye = rays.first?.0, plane.isInFront(eye) else { return nil }
        return plane
    }

    /// The Phase 0 four-point mapping from the samples nearest each corner, when they form a usable quadrilateral.
    static func fallbackMapping(samples: [CalibrationSample]) -> Calibration? {
        let corners = [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)]
        let chosen = corners.compactMap { corner in samples.min { $0.target.distance(to: corner) < $1.target.distance(to: corner) } }
        guard chosen.count == 4, Set(chosen.map { "\($0.target.x),\($0.target.y)" }).count == 4 else { return nil }
        return Calibration(camera: chosen.map(\.fingertipImage), desktop: chosen.map(\.target))
    }
}
