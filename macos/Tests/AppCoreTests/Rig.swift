import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Settings
import Simulation
import Spatial
import SpatialSimulation

/// The app as the headless test builds it: the same `AppComposition` the Mac app builds, with the pieces only a Mac can supply
/// replaced by recorders. Nothing here is a second wiring of the modules; it is only the sensors and the screen.
final class Rig: IntentContext {
    let scene = SceneLibrary.laptop13
    let store = MemoryStore()
    let recorder = CommandRecorder()
    let presenter = RecordingPresenter()
    var accessibilityGranted = false
    private(set) var composition: AppComposition!

    var session: AppSession { composition.session }
    var engine: IntentEngine { composition.engine }

    init() {
        let bounds = scene.screens[0].bounds
        let layout = StaticDisplayLayout(displays: [.init(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height))])
        composition = AppComposition(context: self, commands: recorder, presenter: presenter, layout: layout, displays: SceneDisplays(scene: scene),
                                     store: store, effects: nil, desktopSignature: { "test-desktop" })
        session.cameraID = "sim"
        session.cameraMountDisplayID = 1
        session.accessibilityGranted = { [unowned self] in self.accessibilityGranted }
    }

    var isLive: Bool { true }
    var isCalibrating: Bool { false }
    var selectedCameraID: String? { "sim" }
    var pinchSensitivity: Double { 0.4 }
    var routes: [Route] { CalibrationStore(store: store).load().map(\.route) + session.provisionalRoutes }
    var radialMenuItems: [RadialMenuItem] { composition.radialMenuItems }
    var helpLines: [String] { composition.helpLines() }

    /// What the app does with every camera frame.
    func feed(_ frame: HandFrame) {
        recorder.now = frame.time
        session.tick(now: frame.time)
        session.receive(frame)
    }
}

struct SceneDisplays: DisplaySizeProviding {
    let scene: SpatialScene
    var displayIDs: [UInt32] { scene.screens.map(\.displayID) }
    func bounds(of id: UInt32) -> DesktopRect? { scene.screens.first { $0.displayID == id }?.bounds }
    func reportedSizeMM(of id: UInt32) -> (width: Double, height: Double)? {
        scene.screens.first { $0.displayID == id }.map { ($0.plane.widthMM, $0.plane.heightMM) }
    }
}

final class RecordingPresenter: IntentPresenter {
    private(set) var events: [HologramEvent] = []
    private(set) var gestures: [String] = []
    func setGesture(_ text: String) { gestures.append(text) }
    func setStatus(_ text: String) {}
    func setCloseTabStatus(_ text: String) {}
    func hideCloseTabStatus() {}
    func showTarget(at point: CGPoint, message: String, live: Bool) {}
    func hideTarget() {}
    func hologram(_ event: HologramEvent) { events.append(event) }
}

/// The person, camera and room of the spatial simulation, stepped at 30 frames a second, with the face tracker running at 12.
struct Room {
    let scene = SceneLibrary.laptop13
    let user: TrueUser
    var sensor: Sensor
    var estimator = FaceGeometryEstimator(intrinsics: .assumed(width: 640, height: 480))
    var head: HeadPose
    var time: Double
    var aim: Vec3?
    private var lastFace = -1.0
    private var random: SeededRandom

    init(seed: UInt64, start: Double) {
        let root = SeededRandom(seed: seed)
        var people = root.forked("user")
        user = TrueUser.random(&people)
        let noise = SpatialNoise.typical
        sensor = Sensor(trueIntrinsics: CameraIntrinsics(width: 640, height: 480, horizontalFOVDegrees: 62), face: noise.face, hand: noise.hand,
                        random: root.forked("sensor"))
        head = scene.seat
        random = root.forked("script")
        time = start
    }

    var screen: TrueScreen { scene.screens[0] }

    func desktopPoint(_ s: Double, _ t: Double) -> CGPoint {
        CGPoint(x: screen.bounds.x + s * screen.bounds.width, y: screen.bounds.y + t * screen.bounds.height)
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

    /// Runs the face tracker if it is due at `now` (12 times a second). `ran` is false between runs.
    mutating func face(at now: Double) -> (ran: Bool, face: FaceEstimate?) {
        guard now - lastFace >= 1.0 / 12 else { return (false, nil) }
        lastFace = now
        return (true, sensor.observeFace(head: head, user: user, dt: 1.0 / 12).flatMap { estimator.estimate($0, at: now) })
    }

    /// One camera frame. `pose` nil lowers the hand. `face` is the tracker's result when it ran for this frame.
    mutating func step(pose: HandPoseBlend?) -> (frame: HandFrame, faceRan: Bool, face: FaceEstimate?) {
        time += 1.0 / 30
        let (ran, face) = self.face(at: time)
        var hands: [TrackedHand] = []
        if let pose, let target = aim {
            let eye = head.sightingPoint(user)
            let tip = eye + (target - eye).normalized * reachInView(from: eye, toward: target)
            if let hand = sensor.observeHand(tip: tip, direction: (target - eye).normalized, user: user, pose: pose) { hands = [hand] }
        }
        return (HandFrame(source: "sim", time: time, aspectRatio: 4.0 / 3, hands: hands), ran, face)
    }

    /// Steps for `seconds`, handing the face and the frame to `rig`, and aiming at (`s`, `t`) of the screen if given.
    mutating func run(_ seconds: Double, rig: Rig, pose: HandPoseBlend?, at target: (s: Double, t: Double)? = nil, each: (() -> Void)? = nil) {
        if let target { aim = screen.plane.point(s: target.s, t: target.t) }
        let end = time + seconds
        while time < end - 1e-9 {
            let out = step(pose: pose)
            if out.faceRan { rig.session.receive(face: out.face, at: out.frame.time) }
            rig.feed(out.frame)
            each?()
        }
    }
}
