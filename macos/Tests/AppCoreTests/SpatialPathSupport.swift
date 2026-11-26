import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Settings
import Simulation
import Spatial
import SpatialSimulation

/// The desktop as the headless spatial tests present it: the scene's displays, with bounds a test can change after calibration to
/// stand for the user rearranging their screens.
final class SpatialDisplays: DisplaySizeProviding {
    let scene: SpatialScene
    var moved: [UInt32: DesktopRect] = [:]

    init(scene: SpatialScene) { self.scene = scene }

    var displayIDs: [UInt32] { scene.screens.map(\.displayID) }
    func bounds(of id: UInt32) -> DesktopRect? { moved[id] ?? scene.screens.first { $0.displayID == id }?.bounds }
    func reportedSizeMM(of id: UInt32) -> (width: Double, height: Double)? {
        scene.screens.first { $0.displayID == id }?.reportedMM
    }
}

/// The app as the spatial path tests build it: the same `AppComposition` the Mac app builds, over any scene of the spatial simulation
/// instead of the one 13-inch laptop `Rig` is fixed to. `store` can be shared between two rigs to stand for two launches of the app.
final class SpatialRig: IntentContext {
    let scene: SpatialScene
    let store: MemoryStore
    let displays: SpatialDisplays
    let recorder = CommandRecorder()
    let presenter = RecordingPresenter()
    private(set) var composition: AppComposition!
    private(set) var recalibrationRaised: [String] = []

    var session: AppSession { composition.session }
    var engine: IntentEngine { composition.engine }

    /// `builtInCamera` tells calibration the camera sits in the bezel of the scene's mount display, as the app does for a laptop.
    init(scene: SpatialScene, store: MemoryStore = MemoryStore(), builtInCamera: Bool) {
        self.scene = scene; self.store = store
        displays = SpatialDisplays(scene: scene)
        let layout = StaticDisplayLayout(displays: scene.screens.map {
            .init(id: $0.displayID, name: "Display \($0.displayID)", frame: CGRect(x: $0.bounds.x, y: $0.bounds.y, width: $0.bounds.width, height: $0.bounds.height))
        })
        composition = AppComposition(context: self, commands: recorder, presenter: presenter, layout: layout, displays: displays,
                                     store: store, effects: nil, desktopSignature: { "test-desktop" })
        session.cameraID = "sim"
        session.cameraMountDisplayID = builtInCamera ? scene.cameraMount?.displayID : nil
        session.onRecalibrationNeeded = { [unowned self] hint in self.recalibrationRaised.append(hint) }
    }

    var isLive: Bool { true }
    var isCalibrating: Bool { false }
    var selectedCameraID: String? { "sim" }
    var pinchSensitivity: Double { 0.4 }
    var routes: [Route] { CalibrationStore(store: store).load().map(\.route) + session.provisionalRoutes }

    /// What the app does with every camera frame.
    func feed(_ frame: HandFrame) {
        recorder.now = frame.time
        session.tick(now: frame.time)
        session.receive(frame)
    }

    /// The cursor the engine would draw at `time`, in desktop points.
    func cursor(at time: Double) -> CGPoint? { engine.cursor(at: time) }
}

/// Where the user aims: a position on one display, as fractions of its width and height.
struct SpatialTarget {
    var display: UInt32
    var s: Double
    var t: Double
}

/// What one frame looked like from the app: the pointing mode, the pointer's own output and the cursor the engine drew.
struct SpatialSample {
    var time: Double
    var mode: PointingMode?
    var output: CGPoint?
    var cursor: CGPoint?
    var handFromEye: Vec3?
}

/// The person, camera and room of any spatial scene, stepped at 30 frames a second, with the face tracker running at 12.
struct SpatialRoom {
    var scene: SpatialScene
    let user: TrueUser
    var sensor: Sensor
    var estimator = FaceGeometryEstimator(intrinsics: .assumed(width: 640, height: 480))
    var head: HeadPose
    var time: Double
    var aim: Vec3?
    /// Where the fingertip is relative to the sighting eye while the user works the air trackpad, instead of on the line toward `aim`.
    var handFromEye: Vec3?
    var faceVisible = true
    /// Amplitude, in millimetres across the screen, of a slow sway of the aim at 0.8 Hz. It keeps the hand from holding still long
    /// enough for the engine's two-second target lock to freeze the cursor, which would hide what a test wants to see.
    var wobbleMM = 0.0
    private var lastFace = -1.0

    init(scene: SpatialScene, seed: UInt64, start: Double = StreamGenerator.epoch) {
        let root = SeededRandom(seed: seed)
        var people = root.forked("user")
        user = TrueUser.random(&people)
        let noise = SpatialNoise.typical
        sensor = Sensor(trueIntrinsics: CameraIntrinsics(width: 640, height: 480, horizontalFOVDegrees: 62), face: noise.face, hand: noise.hand,
                        random: root.forked("sensor"))
        self.scene = scene
        head = scene.seat
        time = start
    }

    func screen(_ id: UInt32) -> TrueScreen { scene.screens.first { $0.displayID == id }! }

    func desktopPoint(_ target: SpatialTarget) -> CGPoint {
        let bounds = screen(target.display).bounds
        return CGPoint(x: bounds.x + target.s * bounds.width, y: bounds.y + target.t * bounds.height)
    }

    var eye: Vec3 { head.sightingPoint(user) }

    /// The angle at the sighting eye between two desktop points, through the true screens.
    func angleDegrees(_ a: CGPoint, _ b: CGPoint) -> Double? {
        func physical(_ p: CGPoint) -> Vec3? {
            guard let screen = scene.screens.first(where: { $0.bounds.contains(x: p.x, y: p.y) }) else { return nil }
            let n = screen.bounds.normalized(x: p.x, y: p.y)
            return screen.plane.point(s: n.s, t: n.t)
        }
        guard let pa = physical(a), let pb = physical(b) else { return nil }
        return (pa - eye).angle(to: pb - eye) * 180 / .pi
    }

    /// How far out the user holds the finger: their reach, pulled back until the fingertip is well inside the camera's view.
    private func reachInView(from eye: Vec3, toward target: Vec3) -> Double {
        let direction = (target - eye).normalized
        var reach = user.reach(toward: (target - eye).length)
        let camera = sensor.trueIntrinsics
        let limitX = 0.85 * camera.width / 2 / camera.focalLength, limitY = 0.85 * camera.height / 2 / camera.focalLength
        while reach > 150 {
            let tip = sensor.bump.transposed * (eye + direction * reach)
            if tip.z > 150, abs(tip.x / tip.z) < limitX, abs(tip.y / tip.z) < limitY { break }
            reach -= 20
        }
        return max(150, reach)
    }

    /// Where the fingertip is when the user points at `target` along the line from the eye.
    func lineTip(toward target: Vec3) -> Vec3 {
        let eye = self.eye
        return eye + (target - eye).normalized * reachInView(from: eye, toward: target)
    }

    mutating func face(at now: Double) -> (ran: Bool, face: FaceEstimate?) {
        guard now - lastFace >= 1.0 / 12 else { return (false, nil) }
        lastFace = now
        let tracked = sensor.observeFace(head: head, user: user, dt: 1.0 / 12)
        return (true, faceVisible ? tracked.flatMap { estimator.estimate($0, at: now) } : nil)
    }

    /// One camera frame. `pose` nil lowers the hand.
    mutating func step(pose: HandPoseBlend?) -> (frame: HandFrame, faceRan: Bool, face: FaceEstimate?) {
        time += 1.0 / 30
        let (ran, face) = self.face(at: time)
        var hands: [TrackedHand] = []
        if let pose, let aim {
            let eye = self.eye
            let target = aim + Vec3(wobbleMM * sin(2 * .pi * 0.8 * time), 0, 0)
            let tip = handFromEye.map { eye + $0 } ?? lineTip(toward: target)
            if let hand = sensor.observeHand(tip: tip, direction: (target - eye).normalized, user: user, pose: pose) { hands = [hand] }
        }
        return (HandFrame(source: "sim", time: time, aspectRatio: 4.0 / 3, hands: hands), ran, face)
    }

    /// One frame handed to `rig` the way the app receives it.
    private mutating func frame(_ rig: SpatialRig, pose: HandPoseBlend?) {
        let out = step(pose: pose)
        if out.faceRan { rig.session.receive(face: out.face, at: out.frame.time) }
        rig.feed(out.frame)
    }

    /// Steps for `seconds`, aiming at `target` if given and moving the head to `headTo` if given. `each` runs after every frame.
    mutating func run(_ seconds: Double, rig: SpatialRig, pose: HandPoseBlend?, at target: SpatialTarget? = nil, headTo: HeadPose? = nil,
                      each: ((SpatialRoom) -> Void)? = nil) {
        if let target { aim = screen(target.display).plane.point(s: target.s, t: target.t) }
        let from = head, begin = time, end = time + seconds
        while time < end - 1e-9 {
            if let headTo {
                let u = Self.minimumJerk((time + 1.0 / 30 - begin) / seconds)
                head = HeadPose(midpoint: Vec3.mix(from.midpoint, headTo.midpoint, u), yaw: from.yaw + (headTo.yaw - from.yaw) * u,
                                pitch: from.pitch + (headTo.pitch - from.pitch) * u)
            }
            frame(rig, pose: pose)
            each?(self)
        }
    }

    static func minimumJerk(_ u: Double) -> Double {
        let x = min(1, max(0, u))
        return x * x * x * (10 - 15 * x + 6 * x * x)
    }

    /// Points at `target` for `seconds`, then returns the cursor the engine draws and the pointer's mode.
    mutating func point(at target: SpatialTarget, rig: SpatialRig, settle: Double = 0.7, hold: Double = 1.0) -> CGPoint? {
        run(settle, rig: rig, pose: .point, at: target)
        run(hold, rig: rig, pose: .point)
        return rig.cursor(at: time)
    }

    /// Runs the app's "where are your screens" step with the person pointing at each target it shows and then sitting elsewhere.
    mutating func calibrate(_ rig: SpatialRig, file: StaticString = #filePath, line: UInt = #line) {
        guard rig.session.beginScreenCalibration(now: time) else { return XCTFail("screen calibration did not start", file: file, line: line) }
        var key = "", from = screen(rig.scene.screens[0].displayID).plane.point(s: 0.5, t: 1.2), target = from
        var moveStart = time, headStart = head.midpoint, moving = false
        let start = time
        while rig.session.stage == .screenCalibration, let calibration = rig.session.screenCalibration {
            if time - start > 240 { return XCTFail("screen calibration did not finish: \(calibration.diagnostics)", file: file, line: line) }
            var pose: HandPoseBlend?
            switch calibration.phase {
            case .pointing:
                moving = false
                if let shown = calibration.target {
                    let next = "\(shown.displayID)/\(shown.position.x)/\(shown.position.y)/\(calibration.samples.count)"
                    if next != key {
                        key = next; from = aim ?? from
                        target = screen(shown.displayID).plane.point(s: shown.position.x, t: shown.position.y)
                        moveStart = time
                    }
                    aim = Vec3.mix(from, target, Self.minimumJerk((time - moveStart) / 0.5))
                }
                pose = .point
            case .moveHead:
                if !moving { moving = true; moveStart = time; headStart = head.midpoint }
                head = HeadPose(midpoint: Vec3.mix(headStart, scene.seat.midpoint + scene.secondSeat, Self.minimumJerk((time - moveStart) / 1.2)))
            default:
                break
            }
            frame(rig, pose: pose)
        }
        head = scene.seat
        aim = nil
        XCTAssertEqual(rig.session.stage, .idle, "screen calibration ended with: \(rig.session.notice ?? "-")", file: file, line: line)
    }

    /// The closed loop of a person steering the air trackpad by eye: the hand moves in the direction of the error between the
    /// cursor they saw 0.15 s ago and the target, fast enough to close most of it in 0.35 s at the trackpad's gain, and is lowered
    /// and raised again at a comfortable rest when it has travelled 180 mm. It ends `hold` seconds after the cursor first came within
    /// one degree of the target (a longer hold would trip the engine's two-second target lock), or after `timeout` seconds.
    /// `acquired` is the seconds until that first came about, and `held` the distance in points from the target over the hold.
    mutating func steer(toward target: CGPoint, rig: SpatialRig, timeout: Double, hold: Double = 0.8,
                        record: ((SpatialSample) -> Void)? = nil) -> (acquired: Double?, held: [Double]) {
        let begin = time
        var seen: [(time: Double, cursor: CGPoint)] = []
        var offset = Vec3.zero
        var rest = handFromEye ?? Vec3.zero
        let gain = SpatialPointerConfiguration.standard.trackpad.pointsPerMM * 0.8
        var acquired: Double?
        var held: [Double] = []
        while time - begin < timeout {
            if let acquired, time - begin - acquired >= hold { break }
            if let cursor = rig.cursor(at: time) {
                seen.append((time, cursor))
                if acquired != nil { held.append(distance(cursor, target)) }
            }
            if let old = seen.last(where: { $0.time <= time - 0.15 }) {
                if acquired == nil, let degrees = angleDegrees(old.cursor, target), degrees <= 1 { acquired = time - begin }
                let step = 1 / 30.0 / 0.35 / gain
                offset = offset + Vec3(-(target.x - old.cursor.x) * step, (target.y - old.cursor.y) * step, 0)
            }
            if offset.length > 180 {
                let lowered = time
                handFromEye = nil
                while time - lowered < 0.35 { frame(rig, pose: nil); record?(sample(rig)) }
                rest = (Vec3.zero - eye).normalized * 350 + Vec3(0, 120, 0)
                offset = .zero
                seen.removeAll()
                continue
            }
            handFromEye = rest + offset
            frame(rig, pose: .point)
            record?(sample(rig))
        }
        return (acquired, held)
    }

    func sample(_ rig: SpatialRig) -> SpatialSample {
        let output = rig.session.resolver?.lastOutput
        return SpatialSample(time: time, mode: rig.session.resolver?.mode, output: output.map { CGPoint(x: $0.x, y: $0.y) }, cursor: rig.cursor(at: time), handFromEye: handFromEye)
    }
}

extension SpatialRig {
    /// A rig whose person has been through "where are your screens" in `scene`, with the spatial pointer on the engine's aim path.
    static func calibrated(_ scene: SpatialScene, seed: UInt64, store: MemoryStore = MemoryStore(), builtInCamera: Bool = true,
                           file: StaticString = #filePath, line: UInt = #line) -> (rig: SpatialRig, room: SpatialRoom) {
        let rig = SpatialRig(scene: scene, store: store, builtInCamera: builtInCamera)
        var room = SpatialRoom(scene: scene, seed: seed)
        room.calibrate(rig, file: file, line: line)
        XCTAssertTrue(rig.session.isSpatialActive, "calibration did not leave the spatial pointer on: \(rig.session.notice ?? "-")", file: file, line: line)
        return (rig, room)
    }
}

func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// The largest frame-to-frame step of `points`, in the window from `start` for `length` seconds.
func largestStep(_ samples: [SpatialSample], from start: Double, length: Double, of position: KeyPath<SpatialSample, CGPoint?>) -> Double {
    var largest = 0.0
    var previous: CGPoint?
    for sample in samples where sample.time >= start && sample.time <= start + length {
        defer { previous = sample[keyPath: position] }
        guard let now = sample[keyPath: position], let before = previous else { continue }
        largest = max(largest, distance(now, before))
    }
    return largest
}
