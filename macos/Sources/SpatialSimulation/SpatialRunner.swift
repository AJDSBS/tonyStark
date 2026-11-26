import Foundation
import Gestures
import Perception
import Simulation
import Spatial

/// One pointing sample taken while the simulated user held still on a target.
public struct HoldSample {
    public var errorDegrees: Double
    public var errorPoints: Double
    /// The same frame through the Phase 0 four-point mapping (the "before").
    public var baselineDegrees: Double?
    public var baselinePoints: Double?
    /// Taken after the user moved away from where they calibrated.
    public var afterMove: Bool
    public var mode: PointingMode
    /// The display the user truly pointed at, and the one the cursor was on.
    public var truthDisplay: UInt32? = nil
    public var cursorDisplay: UInt32? = nil
}

/// A change of pointing mode and how much the cursor jumped at it, beyond what the hand did.
public struct TransitionSample {
    public var from: PointingMode
    public var to: PointingMode
    /// Largest per-frame cursor step in the 0.3 s after the change, minus the true aim's step, in points, after the
    /// cursor smoother (what the user sees) and before it (the pointer's own output).
    public var jumpPoints: Double
    public var rawJumpPoints: Double
    /// How far the cursor would have jumped with no handoff.
    public var unhandledPoints: Double
}

public struct SpatialRunResult {
    public var scene: String
    public var seed: UInt64
    public var calibrationFailure: String?
    public var calibrationResidualDegrees: Double?
    public var calibrationDiagnostics = ""
    public var injectedOutliers = 0
    public var caughtOutliers = 0
    public var falseRejections = 0
    public var capturedSamples = 0
    public var holds: [HoldSample] = []
    public var holdFrames = 0
    public var holdFramesWithCursor = 0
    public var modeChanges = 0
    public var expectedModeChanges: ClosedRange<Int>
    public var transitions: [TransitionSample] = []
<<<<<<< HEAD
    /// True HUD angle over the intended one, minus 1, with viewing-angle sizing and with a fixed size.
    public var hudErrors: [Double] = []
    public var hudFixedErrors: [Double] = []
    public var hudClampedFrames = 0
    public var recalibrationFlagged = false
=======
    /// True HUD angle over the intended one, minus 1, with viewing-angle sizing on screens whose size the system
    /// reports, on screens whose size calibration had to estimate, and with a fixed size on all of them.
    public var hudErrors: [Double] = []
    public var hudEstimatedSizeErrors: [Double] = []
    public var hudFixedErrors: [Double] = []
    public var hudClampedFrames = 0
    /// Air-trackpad target acquisition, where the user steers the cursor onto the target by eye: the angle at the
    /// eye between cursor and target once the user holds, and the seconds until the cursor first came within
    /// `SpatialRunner.acquiredDegrees` (nil when it never did within the time allowed).
    public var trackpadErrors: [Double] = []
    public var trackpadErrorPoints: [Double] = []
    public var trackpadAcquisition: [Double?] = []
    public var recalibrationFlagged = false
    public var recalibrationReason: String?
>>>>>>> origin/capy/phase-4-any-screen
    public var invalidatesCalibration: Bool
    public var calibrated: Bool { calibrationFailure == nil }
}

/// The noise and the people the spatial bench draws. `typical` is the scorecard; `noisy` doubles the tracker error.
public struct SpatialNoise {
    public var face: FaceNoise
    public var hand: NoiseModel
    /// Standard deviation of where a person aims at a calibration target, radians, and the chance they aim somewhere
    /// else entirely (4 to 10 degrees off).
    public var aimSigma: Double
    public var aimOutlierRate: Double
    public var headSwayMM: Double
    public var tremorMM: Double
    /// The camera's true horizontal field of view is drawn from this range; the pointer assumes 68 degrees.
    public var fieldOfView: ClosedRange<Double>

    public static let typical = SpatialNoise(face: .typical, hand: .typical, aimSigma: 0.5 * .pi / 180, aimOutlierRate: 0.06,
                                             headSwayMM: 6, tremorMM: 1, fieldOfView: 62...74)
    /// No tracker error, no aiming error, no sway: what is left is the model itself.
    public static let none = SpatialNoise(face: FaceNoise(centrePixels: 0, contourPixels: 0, radiusBiasPixels: 0, radiusBiasTau: 1, poseRadians: 0,
                                                          missRate: 0, outlierRate: 0, occlusionRate: 0),
                                          hand: .none, aimSigma: 0, aimOutlierRate: 0, headSwayMM: 0, tremorMM: 0, fieldOfView: 68...68)

    public static var noisy: SpatialNoise {
        var n = typical
        n.face.centrePixels *= 2; n.face.contourPixels *= 2; n.face.missRate *= 2; n.face.outlierRate *= 2
        n.hand = .noisy
        return n
    }
}

public enum SpatialRunner {
    public static let frameRate = 30.0
<<<<<<< HEAD
=======
    /// The simulated user's visual reaction time, how long they take to close most of an error they see, and how
    /// long they get to bring the trackpad cursor onto a target before they hold.
    public static let reactionTime = 0.15
    public static let steeringTime = 0.35
    public static let acquisitionTime = 2.0
    public static let acquiredDegrees = 1.0
    public static let clutchReachMM = 180.0
>>>>>>> origin/capy/phase-4-any-screen
    public static let faceRate = 12.0

    public static func seed(scene: String, index: Int) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(scene)#\(index)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return hash
    }

    public static func run(_ scene: SpatialScene, seed: UInt64, noise: SpatialNoise = .typical, trace: ((String) -> Void)? = nil) -> SpatialRunResult {
        var world = SimulatedWorld(scene: scene, seed: seed, noise: noise)
        world.trace = trace
        var result = SpatialRunResult(scene: scene.name, seed: seed, expectedModeChanges: scene.expectedModeChanges,
                                      invalidatesCalibration: scene.invalidatesCalibration)
        guard let model = world.calibrate(into: &result) else { return result }
        world.use(model: model, into: &result)
        return result
    }
}

/// One use-phase frame as recorded for the transition analysis.
struct RecordedFrame {
    var time: Double
    var mode: PointingMode?
    var shown: (x: Double, y: Double)?
    var final: (x: Double, y: Double)?
    var truth: (x: Double, y: Double)?
    var offset: Double
}

/// The simulated person, camera and screens, stepped frame by frame.
struct SimulatedWorld {
    let scene: SpatialScene
    let noise: SpatialNoise
    let user: TrueUser
    let assumed = CameraIntrinsics.assumed(width: 640, height: 480)
    var sensor: Sensor
    var estimator: FaceGeometryEstimator
    var random: SeededRandom
    var time = 0.0
    var base: HeadPose
    var gaze = (yaw: 0.0, pitch: 0.0)
    var sway: [OrnsteinUhlenbeck]
    var tremor: [OrnsteinUhlenbeck]
    var lastFaceRun = -1.0
    var latestFace: FaceEstimate?
    var occludedUntil = -1.0
    var aimPoint: Vec3?
    var trace: ((String) -> Void)?
<<<<<<< HEAD
=======
    /// Where the fingertip is while the user works the air trackpad, instead of on the line toward `aimPoint`.
    var handOverride: Vec3?
>>>>>>> origin/capy/phase-4-any-screen

    init(scene: SpatialScene, seed: UInt64, noise: SpatialNoise) {
        self.scene = scene; self.noise = noise
        let root = SeededRandom(seed: seed)
        var people = root.forked("user")
        user = TrueUser.random(&people)
        var camera = root.forked("camera")
        let fov = camera.uniform(noise.fieldOfView.lowerBound, noise.fieldOfView.upperBound)
        sensor = Sensor(trueIntrinsics: CameraIntrinsics(width: 640, height: 480, horizontalFOVDegrees: fov), face: noise.face,
                        hand: noise.hand, random: root.forked("sensor"))
        estimator = FaceGeometryEstimator(intrinsics: CameraIntrinsics.assumed(width: 640, height: 480))
        random = root.forked("script")
        base = scene.seat
        var motion = root.forked("motion")
        sway = (0..<3).map { _ in OrnsteinUhlenbeck(sigma: noise.headSwayMM, tau: 1.5, random: &motion) }
        tremor = (0..<3).map { _ in OrnsteinUhlenbeck(sigma: noise.tremorMM, tau: 0.4, random: &motion) }
    }

    var head: HeadPose {
        HeadPose(midpoint: base.midpoint + Vec3(sway[0].value, sway[1].value, sway[2].value),
                 yaw: base.yaw + gaze.yaw, pitch: base.pitch + gaze.pitch)
    }

    func screen(_ id: UInt32) -> TrueScreen { scene.screens.first { $0.displayID == id }! }

    static func minimumJerk(_ u: Double) -> Double {
        let x = min(1, max(0, u))
        return x * x * x * (10 - 15 * x + 6 * x * x)
    }

    /// Advances one camera frame. Returns the trackers' outputs and the true fingertip.
    mutating func step(pointing: Bool, faceHidden: Bool = false) -> (face: FaceEstimate?, hand: TrackedHand?, tip: Vec3?) {
        let dt = (1 / SpatialRunner.frameRate) * max(0.6, 1 + 0.05 * random.gaussian())
        time += dt
        for i in sway.indices { sway[i].advance(by: dt, random: &random); tremor[i].advance(by: dt, random: &random) }
        if let aim = aimPoint {
            let d = aim - head.midpoint
            let wantYaw = 0.4 * atan2(-d.x, -d.z), wantPitch = 0.3 * atan2(-d.y, hypot(d.x, d.z))
            let k = 1 - exp(-dt / 0.3)
            gaze = (gaze.yaw + (wantYaw - gaze.yaw) * k, gaze.pitch + (wantPitch - gaze.pitch) * k)
        }
        if time > occludedUntil, random.chance(noise.face.occlusionRate * dt) { occludedUntil = time + random.uniform(0.2, 0.8) }
        if time - lastFaceRun >= 1 / SpatialRunner.faceRate {
            lastFaceRun = time
            let tracked = faceHidden || time < occludedUntil ? nil : sensor.observeFace(head: head, user: user, dt: 1 / SpatialRunner.faceRate)
            latestFace = tracked.flatMap { estimator.estimate($0, at: time) }
        }
        let face = latestFace.flatMap { time - $0.time <= 0.15 ? $0 : nil }
        guard pointing, let aim = aimPoint else { return (face, nil, nil) }
        let s = head.sightingPoint(user)
<<<<<<< HEAD
        let tip = s + (aim - s).normalized * reachInView(from: s, toward: aim) + Vec3(tremor[0].value, tremor[1].value, tremor[2].value)
=======
        let tremor = Vec3(tremor[0].value, tremor[1].value, tremor[2].value)
        let tip = (handOverride ?? s + (aim - s).normalized * reachInView(from: s, toward: aim)) + tremor
>>>>>>> origin/capy/phase-4-any-screen
        return (face, sensor.observeHand(tip: tip, direction: (aim - s).normalized, user: user), tip)
    }

    /// How far out the user holds their finger: their full reach, at most 60 % of the way to a near screen, and pulled
    /// back toward the eye until the fingertip is well inside the camera's view, as the calibration hint asks.
    func reachInView(from eye: Vec3, toward aim: Vec3) -> Double {
        let direction = (aim - eye).normalized
        var reach = user.reach(toward: (aim - eye).length)
        let camera = sensor.trueIntrinsics
        let limitX = 0.85 * camera.width / 2 / camera.focalLength, limitY = 0.85 * camera.height / 2 / camera.focalLength
        while reach > 150 {
            let tip = sensor.bump.transposed * (eye + direction * reach)
            if tip.z > 150, abs(tip.x / tip.z) < limitX, abs(tip.y / tip.z) < limitY { break }
            reach -= 20
        }
        return max(150, reach)
    }

    /// Where a person aiming at `target` actually points, with their aiming error.
    mutating func aimed(at target: Vec3, from eye: Vec3, outlier: Bool) -> Vec3 {
        let d = target - eye
        let axis1 = d.cross(Vec3(0, 1, 0)).normalized, axis2 = d.cross(axis1).normalized
        let angle: (Double, Double)
        if outlier {
            let size = random.uniform(4, 10) * .pi / 180, direction = random.uniform(0, 2 * .pi)
            angle = (size * cos(direction), size * sin(direction))
        } else {
            angle = (noise.aimSigma * random.gaussian(), noise.aimSigma * random.gaussian())
        }
        return eye + (Mat3.rotation(axis1 * angle.0 + axis2 * angle.1) * d)
    }

    mutating func calibrate(into result: inout SpatialRunResult) -> SpatialModel? {
        let screens = scene.screens.map {
            CalibrationScreen(displayID: $0.displayID, bounds: $0.bounds,
                              size: PhysicalSize.resolve(reportedWidthMM: $0.reportedMM?.width, reportedHeightMM: $0.reportedMM?.height,
                                                         widthPoints: $0.bounds.width, heightPoints: $0.bounds.height),
                              cameraMount: scene.cameraMount?.displayID == $0.displayID ? scene.cameraMount?.mount : nil)
        }
        let session = ScreenCalibrationSession(screens: screens, cameraID: "sim", intrinsics: assumed)
        var currentKey = ""
        var currentOutlier = false
        var outlierFlags: [Bool] = []
        var from: Vec3?
        var target: Vec3?
        var moveStart = 0.0
        var seatStart: HeadPose?
        while time < 240 {
            switch session.phase {
            case .pointing:
                guard let shown = session.target else { break }
                let key = "\(shown.displayID)/\(shown.position.x)/\(shown.position.y)/\(session.samples.count)"
                if key != currentKey {
                    currentKey = key
                    currentOutlier = random.chance(noise.aimOutlierRate)
                    from = aimPoint ?? screen(shown.displayID).plane.point(s: 0.5, t: 1.2)
                    target = aimed(at: screen(shown.displayID).plane.point(s: shown.position.x, t: shown.position.y),
                                   from: head.sightingPoint(user), outlier: currentOutlier)
                    moveStart = time
                }
                if let from, let target { aimPoint = Vec3.mix(from, target, Self.minimumJerk((time - moveStart) / 0.5)) }
                let before = session.samples.count
                let frame = step(pointing: true)
                session.observe(time: time, face: frame.face, hand: frame.hand, pointing: frame.hand != nil)
                if session.samples.count > before {
                    outlierFlags.append(currentOutlier)
                }
            case .moveHead:
                let startPose = seatStart ?? base
                if seatStart == nil { seatStart = base; moveStart = time }
                let u = Self.minimumJerk((time - moveStart) / 1.2)
                base = HeadPose(midpoint: Vec3.mix(startPose.midpoint, scene.seat.midpoint + scene.secondSeat, u), yaw: startPose.yaw,
                                pitch: startPose.pitch)
                let frame = step(pointing: false)
                session.observe(time: time, face: frame.face, hand: nil, pointing: false)
            case .finished, .failed, .cancelled:
                base = scene.seat; aimPoint = nil
                result.calibrationDiagnostics = session.diagnostics
                return finishCalibration(session, outlierFlags: outlierFlags, into: &result)
            }
        }
        result.calibrationFailure = "timed out"
        result.calibrationDiagnostics = session.diagnostics
        return nil
    }

    mutating func finishCalibration(_ session: ScreenCalibrationSession, outlierFlags: [Bool], into result: inout SpatialRunResult) -> SpatialModel? {
        result.capturedSamples = session.samples.count
        result.injectedOutliers = outlierFlags.filter { $0 }.count
        guard let solution = session.solution else {
            if case .failed(let failure) = session.phase { result.calibrationFailure = "\(failure)" } else { result.calibrationFailure = "cancelled" }
            return nil
        }
        result.calibrationResidualDegrees = solution.model.residualDegrees
        if let trace {
            for screen in solution.model.screens {
                let real = self.screen(screen.displayID)
                trace(String(format: "display %u: samples %d centre error %.0f mm, normal error %.1f°, width %.0f vs %.0f mm", screen.displayID,
                             session.samples.filter { $0.displayID == screen.displayID }.count, screen.plane.centre.distance(to: real.plane.centre),
                             screen.plane.inward.angle(to: real.plane.inward) * 180 / .pi, screen.plane.widthMM, real.plane.widthMM))
            }
            let u = solution.model.user
            trace(String(format: "user eye %.3f hand %.3f blend %.2f (true blend %.2f hand %.2f iris %.2f glasses %.2f) rejected %@ residuals %@",
                         u.eyeScale, u.handScale, u.sightingBlend, user.sightingBlend, user.handScale, user.irisMM, user.glasses,
                         solution.rejected.description, solution.residualDegrees.map { String(format: "%.1f", $0) }.joined(separator: " ")))
        }
        for index in solution.rejected {
            if index < outlierFlags.count, outlierFlags[index] { result.caughtOutliers += 1 } else { result.falseRejections += 1 }
        }
        return solution.model
    }

    func truthPoint(tip: Vec3) -> (x: Double, y: Double)? {
        let s = head.sightingPoint(user)
        guard let hit = RayCaster.pick(Ray(origin: s, through: tip), screens: scene.screens.map { ($0.displayID, $0.plane) },
                                       gapTolerance: 6 * .pi / 180) else { return nil }
        return screen(hit.displayID).bounds.point(normalized: hit.s, hit.t)
    }

    /// The physical point on the true screens under a global desktop point.
    func physical(_ p: (x: Double, y: Double)) -> (screen: TrueScreen, point: Vec3)? {
        guard let s = scene.screens.first(where: { $0.bounds.contains(x: p.x, y: p.y) }) else { return nil }
        let n = s.bounds.normalized(x: p.x, y: p.y)
        return (s, s.plane.point(s: n.s, t: n.t))
    }

    func angleDegrees(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double? {
        guard let pa = physical(a)?.point, let pb = physical(b)?.point else { return nil }
        let s = head.sightingPoint(user)
        return (pa - s).angle(to: pb - s) * 180 / .pi
    }

    mutating func use(model: SpatialModel, into result: inout SpatialRunResult) {
        var pointer = SpatialPointer(model: model, desktop: Dictionary(uniqueKeysWithValues: scene.screens.map { ($0.displayID, $0.bounds) }))
        var smoother = CursorSmoother(), smootherDisplay: UInt32?
        var baseline = CursorSmoother(), baselineDisplay: UInt32?
        var monitor = RecalibrationMonitor()
        var sizers: [UInt32: ViewingAngleSizing] = [:]
        let targetDegrees = ViewingAngleSizing.degrees(points: 100, distanceMM: ViewingAngleSizing.Configuration.standard.referenceDistanceMM,
                                                       millimetresPerPoint: ViewingAngleSizing.Configuration.standard.referenceMillimetresPerPoint)
        var frames: [RecordedFrame] = []
        var afterMove = false
        var lastFamily: Bool?
        let start = time

        func smooth(_ shown: (x: Double, y: Double), display: UInt32?, smoother: inout CursorSmoother, current: inout UInt32?,
                    at t: Double) -> (x: Double, y: Double)? {
            guard let display, let bounds = scene.screens.first(where: { $0.displayID == display })?.bounds else { return nil }
            if display != current { smoother.reset(); current = display }
            let n = bounds.normalized(x: shown.x, y: shown.y)
            let e = smoother.update(Point(n.s, n.t), aspect: bounds.height / bounds.width, at: t)
            return bounds.point(normalized: e.position.x, e.position.y)
        }

        func baselinePosition(_ hand: TrackedHand?) -> (x: Double, y: Double, display: UInt32)? {
            guard let image = hand?.image["indexTip"] else { return nil }
            var nearest: (x: Double, y: Double, display: UInt32, distance: Double)?
            for screen in model.screens {
                guard let mapped = screen.fallback?.map(image) else { continue }
                let p = screen.bounds.point(normalized: min(1, max(0, mapped.x)), min(1, max(0, mapped.y)))
                if (-0.03...1.03).contains(mapped.x), (-0.03...1.03).contains(mapped.y) { return (p.x, p.y, screen.displayID) }
                let outside = hypot(max(0, abs(mapped.x - 0.5) - 0.5), max(0, abs(mapped.y - 0.5) - 0.5))
                if nearest == nil || outside < nearest!.distance { nearest = (p.x, p.y, screen.displayID, outside) }
            }
            return nearest.map { ($0.x, $0.y, $0.display) }
        }

<<<<<<< HEAD
        func frame(pointing: Bool, faceHidden: Bool = false, hold: Bool = false) {
=======
        func frame(pointing: Bool, faceHidden: Bool = false, hold: Bool = false, goal: Vec3? = nil) {
>>>>>>> origin/capy/phase-4-any-screen
            let observed = step(pointing: pointing, faceHidden: faceHidden)
            let output = pointer.update(time: time, face: observed.face, hand: observed.hand, pointing: observed.hand != nil)
            if output == nil { smoother.reset(); smootherDisplay = nil }
            let truth = observed.tip.flatMap { truthPoint(tip: $0) }
            var final: (x: Double, y: Double)?
            if let output {
                final = smooth((output.x, output.y), display: output.displayID, smoother: &smoother, current: &smootherDisplay, at: time)
                let family = output.mode == .trackpad
                if let lastFamily, lastFamily != family {
                    result.modeChanges += 1
                    trace?(String(format: "t=%.2f mode %@ farness %.2f eye %@ onScreen %d", time, output.mode.rawValue, output.farness, String(describing: output.eye), output.onScreen ? 1 : 0))
                }
                lastFamily = family
                if output.mode == .ray { monitor.recordPointing(onScreen: output.onScreen, at: time) }
            }
            frames.append(RecordedFrame(time: time, mode: output?.mode, shown: output.map { ($0.x, $0.y) }, final: final, truth: truth,
                                offset: pointer.handoffOffset))
<<<<<<< HEAD
            if hold, let truth {
=======
            if hold, let goal {
                result.holdFrames += 1
                if let final, let output, output.mode == .trackpad, let cursor = physical(final) {
                    result.holdFramesWithCursor += 1
                    let eye = head.sightingPoint(user)
                    result.trackpadErrors.append((cursor.point - eye).angle(to: goal - eye) * 180 / .pi)
                    let n = cursor.screen.plane.normalized(goal)
                    let target = cursor.screen.bounds.point(normalized: n.s, n.t)
                    result.trackpadErrorPoints.append(hypot(final.x - target.x, final.y - target.y))
                }
            } else if hold, let truth {
>>>>>>> origin/capy/phase-4-any-screen
                result.holdFrames += 1
                if let final, let output, output.mode != .trackpad, let degrees = angleDegrees(final, truth) {
                    result.holdFramesWithCursor += 1
                    var sample = HoldSample(errorDegrees: degrees, errorPoints: hypot(final.x - truth.x, final.y - truth.y),
                                            baselineDegrees: nil, baselinePoints: nil, afterMove: afterMove, mode: output.mode,
                                            truthDisplay: physical(truth)?.screen.displayID, cursorDisplay: physical(final)?.screen.displayID)
                    if let b = baselinePosition(observed.hand),
                       let smoothed = smooth((b.x, b.y), display: b.display, smoother: &baseline, current: &baselineDisplay, at: time) {
                        sample.baselineDegrees = angleDegrees(smoothed, truth)
                        sample.baselinePoints = hypot(smoothed.x - truth.x, smoothed.y - truth.y)
                    }
                    result.holds.append(sample)
                }
            } else if let b = baselinePosition(observed.hand) {
                _ = smooth((b.x, b.y), display: b.display, smoother: &baseline, current: &baselineDisplay, at: time)
            }
            if let output, let eye = pointer.sightingPoint(at: time) ?? pointer.lastEye, time - start > 2 {
                for screen in model.screens {
                    let onIt = output.displayID == screen.displayID
                    let n = onIt ? screen.bounds.normalized(x: output.x, y: output.y) : (s: 0.5, t: 0.5)
                    var sizer = sizers[screen.displayID] ?? ViewingAngleSizing()
                    let scale = sizer.update(distanceMM: eye.distance(to: screen.plane.point(s: n.s, t: n.t)),
                                             millimetresPerPoint: screen.plane.widthMM / screen.bounds.width, at: time)
                    sizers[screen.displayID] = sizer
                    guard onIt else { continue }
                    let real = self.screen(screen.displayID)
                    let distance = head.midpoint.distance(to: real.plane.point(s: n.s, t: n.t))
                    let shown = ViewingAngleSizing.degrees(points: 100 * scale, distanceMM: distance, millimetresPerPoint: real.millimetresPerPoint)
                    let fixed = ViewingAngleSizing.degrees(points: 100, distanceMM: distance, millimetresPerPoint: real.millimetresPerPoint)
<<<<<<< HEAD
                    result.hudErrors.append(shown / targetDegrees - 1)
=======
                    if screen.reportedSize.isGuess {
                        result.hudEstimatedSizeErrors.append(shown / targetDegrees - 1)
                    } else {
                        result.hudErrors.append(shown / targetDegrees - 1)
                    }
>>>>>>> origin/capy/phase-4-any-screen
                    result.hudFixedErrors.append(fixed / targetDegrees - 1)
                    if sizer.clamped { result.hudClampedFrames += 1 }
                }
            }
        }

<<<<<<< HEAD
=======
        /// In trackpad mode the user steers by eye, as on a trackpad: the hand moves in a comfortable space in front of
        /// them, in the direction of the error between cursor and target they saw `SpatialRunner.reactionTime` ago,
        /// fast enough to close most of it in `SpatialRunner.steeringTime` at the trackpad's typical gain. When the hand
        /// has travelled `SpatialRunner.clutchReachMM` from where it started, they lower it and start again from there.
        func steer(to goal: Vec3, hold seconds: Double) {
            let begin = time
            var acquired: Double?
            let gain = pointer.configuration.trackpad.pointsPerMM * 0.8
            func rest() -> Vec3 {
                let eye = head.sightingPoint(user)
                return eye + (Vec3.zero - eye).normalized * 350 + Vec3(0, 120, 0)
            }
            var anchor = rest(), offset = Vec3.zero
            defer { handOverride = nil }
            while time - begin < SpatialRunner.acquisitionTime + seconds {
                let eye = head.sightingPoint(user)
                if let seen = frames.last(where: { $0.time <= time - SpatialRunner.reactionTime })?.final, let cursor = physical(seen) {
                    if acquired == nil, (cursor.point - eye).angle(to: goal - eye) * 180 / .pi <= SpatialRunner.acquiredDegrees { acquired = time - begin }
                    let n = cursor.screen.plane.normalized(goal)
                    let target = cursor.screen.bounds.point(normalized: n.s, n.t)
                    let step = 1 / SpatialRunner.frameRate / SpatialRunner.steeringTime / gain
                    offset = offset + Vec3(-(target.x - seen.x) * step, (target.y - seen.y) * step, 0)
                }
                if offset.length > SpatialRunner.clutchReachMM {
                    let lowered = time
                    while time - lowered < 0.35 { frame(pointing: false) }
                    anchor = rest(); offset = .zero
                    continue
                }
                handOverride = anchor + offset
                frame(pointing: true, hold: time - begin >= SpatialRunner.acquisitionTime, goal: goal)
            }
            result.trackpadAcquisition.append(acquired)
        }

>>>>>>> origin/capy/phase-4-any-screen
        func aimAt(_ point: Vec3, hold seconds: Double, faceHidden: Bool) {
            let from = aimPoint ?? point
            let begin = time
            while time - begin < 0.5 {
                aimPoint = Vec3.mix(from, point, Self.minimumJerk((time - begin) / 0.5))
                frame(pointing: true)
            }
            aimPoint = point
<<<<<<< HEAD
=======
            if pointer.mode == .trackpad, !faceHidden { steer(to: point, hold: seconds); return }
>>>>>>> origin/capy/phase-4-any-screen
            let holdStart = time
            let hideFrom = random.uniform(0.2, 0.4), hideFor = random.uniform(0.5, 1.0)
            while time - holdStart < seconds {
                let since = time - holdStart
                frame(pointing: true, faceHidden: faceHidden && since >= hideFrom && since < hideFrom + hideFor, hold: since >= 0.35)
            }
        }

        func randomTarget(_ displays: [UInt32]?, random: inout SeededRandom) -> (UInt32, Point) {
            let choices = displays ?? scene.screens.map(\.displayID)
            return (choices[random.int(0...(choices.count - 1))], Point(random.uniform(0.05, 0.95), random.uniform(0.05, 0.95)))
        }

        for step in scene.steps {
            switch step {
            case .move(let to, let seconds):
                afterMove = true
                let from = base, begin = time
                while time - begin < seconds {
                    let u = Self.minimumJerk((time - begin) / seconds)
                    base = HeadPose(midpoint: Vec3.mix(from.midpoint, to.midpoint, u), yaw: from.yaw + (to.yaw - from.yaw) * u,
                                    pitch: from.pitch + (to.pitch - from.pitch) * u)
                    frame(pointing: false)
                }
                base = to
                aimPoint = nil
            case .aim(let count, let displays, let faceHidden):
                for _ in 0..<count {
                    let (id, n) = randomTarget(displays, random: &random)
                    aimAt(screen(id).plane.point(s: n.x, t: n.y), hold: 1.0, faceHidden: faceHidden)
                }
            case .wander(let seconds):
                let begin = time
                guard let centreScreen = scene.screens.first else { continue }
                let rest = centreScreen.plane.centre
                var anchor = rest
                while time - begin < seconds {
                    let offset = Vec3(random.uniform(-0.25, 0.25) * centreScreen.plane.widthMM, random.uniform(-0.25, 0.25) * centreScreen.plane.heightMM, 0)
                    let next = rest + centreScreen.plane.right * offset.x + centreScreen.plane.down * offset.y
                    let moveBegin = time
                    let clutch = random.chance(0.2)
                    while time - moveBegin < 1.2, time - begin < seconds {
                        aimPoint = Vec3.mix(anchor, next, Self.minimumJerk((time - moveBegin) / 0.8))
                        frame(pointing: !(clutch && time - moveBegin < 0.4))
                    }
                    anchor = next
                }
            case .spotCheck:
                let (id, n) = randomTarget(nil, random: &random)
                let target = screen(id).plane.point(s: n.x, t: n.y)
                aimAt(aimed(at: target, from: head.sightingPoint(user), outlier: false), hold: 0.8, faceHidden: false)
                if pointer.mode == .ray, let residual = pointer.residualDegrees(toward: n, on: id) {
                    monitor.recordSpotCheck(residualDegrees: residual)
                }
            case .bump(let rotation):
                sensor.bump = Mat3.rotation(rotation)
            }
        }
        result.recalibrationFlagged = monitor.needsRecalibration
<<<<<<< HEAD
=======
        result.recalibrationReason = monitor.reason.map { String(describing: $0) }
>>>>>>> origin/capy/phase-4-any-screen

        for i in frames.indices.dropFirst() {
            guard let to = frames[i].mode, let from = frames[i - 1].mode, to != from, frames[i].time - frames[i - 1].time < 0.1 else { continue }
            let window = frames[i...].prefix { $0.time - frames[i].time <= 0.3 }
            let before = frames[..<i].suffix(while: { frames[i].time - $0.time <= 0.3 })
            func steps(_ path: KeyPath<RecordedFrame, (x: Double, y: Double)?>, in slice: ArraySlice<RecordedFrame>, previous: RecordedFrame) -> [Double] {
                var last = previous, out: [Double] = []
                for f in slice {
                    defer { last = f }
                    guard let a = f[keyPath: path], let b = last[keyPath: path] else { continue }
                    var step = hypot(a.x - b.x, a.y - b.y)
                    if let ta = f.truth, let tb = last.truth { step -= hypot(ta.x - tb.x, ta.y - tb.y) }
                    out.append(step)
                }
                return out
            }
            let typical = before.count > 1 ? steps(\.final, in: before.dropFirst(), previous: before.first!).max() ?? 0 : 0
            let typicalRaw = before.count > 1 ? steps(\.shown, in: before.dropFirst(), previous: before.first!).max() ?? 0 : 0
            let trackpad = to == .trackpad || from == .trackpad
            let jump = (steps(\.final, in: window, previous: frames[i - 1]).max() ?? 0) - (trackpad ? max(0, typical) : 0)
            let raw = (steps(\.shown, in: window, previous: frames[i - 1]).max() ?? 0) - (trackpad ? max(0, typicalRaw) : 0)
            result.transitions.append(TransitionSample(from: from, to: to, jumpPoints: max(0, jump), rawJumpPoints: max(0, raw),
                                                       unhandledPoints: frames[i].offset))
        }
    }
}

extension ArraySlice {
    func suffix(while predicate: (Element) -> Bool) -> ArraySlice<Element> {
        var start = endIndex
        while start > startIndex, predicate(self[index(before: start)]) { start = index(before: start) }
        return self[start...]
    }
}
