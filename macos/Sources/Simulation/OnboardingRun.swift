import Foundation
import Gestures
import Intent
import Onboarding
import Perception

/// How a simulated person's setup went.
public struct OnboardingOutcome {
    public var completed: Bool
    /// Seconds from the first frame to the end, including the time the system's permission dialogs take.
    public var seconds: Double
    /// The same without waiting on permission dialogs, which the app does not control.
    public var activeSeconds: Double
    public var calibration: Calibration?
    public var profile: PersonalPoseProfile
    public var targets: Int
    /// How well the captured targets agreed with the fitted mapping, as a share of display width.
    public var fitRMS: Double?
    public var retries: Int
    public var hints: Int
    public var practiceSkipped: Bool
    public var log: [String]
    /// The fingertip positions captured for each target.
    public var captures: [Point?]
    /// The light the person ends up with, which can be better than the one they started in if they followed advice.
    public var lighting: LightingCondition
}

/// Plays a simulated person through the real onboarding flow, closed loop: the flow's prompts decide what the person does
/// next, the sensor model turns that into tracker frames, and the flow (and, for the practice click, the real engine)
/// sees only those frames.
public enum OnboardingSimulation {
    public static func run(user: SyntheticUser, seed: UInt64, maxSeconds: Double = 240, plan: CalibrationPlan? = nil) -> OnboardingOutcome {
        var random = SeededRandom(seed: seed).forked("onboarding")
        let epoch = StreamGenerator.epoch
        var sensor = SensorSimulator(profile: user.sensor, seed: seed, handCount: 1)
        let controller = OnboardingController(display: user.display, now: epoch, plan: plan)
        let shape = user.sensor.shape
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 0.95))
        var visible = false
        var log: [String] = []

        func palm(_ display: Point) -> Point { user.pointing.palmCenter(forDisplay: display) }
        var lastDisplayTarget = Point(0.5, 0.5)
        func act(at t: Double, _ build: (inout HandTimeline) -> Void) {
            var next = HandTimeline(start: t, pose: hand.currentPose, center: hand.currentCenter)
            build(&next)
            hand = next
        }
        func travelTime(to p: Point) -> Double {
            min(2.2, (0.45 + 1.3 * lastDisplayTarget.distance(to: p)) * (user.kind == .tv || user.kind == .projector ? 1.3 : 1))
        }
        func truth(_ t: Double) -> [HandTruth] {
            [HandTruth(present: visible, blend: hand.pose.value(at: t), center: hand.center.value(at: t), shape: shape)]
        }

        let cameraReadyAt = epoch + user.cameraPermissionSeconds
        var cameraReported = false
        var permissionGrantAt: Double?
        var lastTransitions = -1
        var actionAt: Double?
        var practiceAttempts = 0
        var practiceEngine: ReplayEngine?
        var practiceSeen = 0
        var nextTick = 0.0
        var lastStep = controller.step
        var hintsSeen = 0
        var lampAt: Double?

        while true {
            guard let delivered = sensor.step(truth: truth) else {
                if sensor.time > maxSeconds { break }
                continue
            }
            let frame = delivered.frame
            let now = frame.time
            if now - epoch > maxSeconds { break }
            if !cameraReported, now >= cameraReadyAt { cameraReported = true; controller.cameraReady(at: now) }
            if let grant = permissionGrantAt, now >= grant { permissionGrantAt = nil; controller.permissionsGranted(at: now) }

            var features: PoseFeatures?, aim: Point?
            if frame.hands.count == 1 {
                let geometry = SpatialHandGeometry(image: frame.hands[0].image, world: frame.hands[0].world)
                features = geometry.features(); aim = frame.hands[0].image["indexTip"]
            }
            controller.update(OnboardingInput(time: now, features: features, aim: aim, light: frame.light))
            // Light too poor to track is the one thing the person fixes when told (a lamp); other conditions they live with.
            if controller.lightingAdvice != nil, sensor.lighting == .veryDim, lampAt == nil { lampAt = now + 6 + user.reaction }
            if let at = lampAt, now >= at, sensor.lighting == .veryDim { sensor.lighting = .dim; log.append(String(format: "%.1fs lamp on", now - epoch)) }
            if controller.step != lastStep { log.append(String(format: "%.1fs %@", now - epoch, "\(controller.step)")); lastStep = controller.step }

            if controller.step == .practice {
                if practiceEngine == nil, let mapping = controller.calibration {
                    let session = ReplaySession(layout: user.layout, routes: [Route(cameraID: "sim", displayID: 1, mapping: mapping)],
                                                selectedCameraID: "sim", pinchSensitivity: controller.profile.pinchSensitivity)
                    practiceEngine = ReplayEngine(session: session, interaction: user.interaction(pose: controller.profile))
                    nextTick = delivered.wall
                }
                if let engine = practiceEngine {
                    while nextTick + Replay.tick < delivered.wall { nextTick += Replay.tick; engine.expire(wall: nextTick) }
                    engine.process(frame, wall: delivered.wall)
                    let commands = engine.commands
                    while practiceSeen < commands.count {
                        if case .click = commands[practiceSeen].command { controller.practiceClicked(at: now) }
                        practiceSeen += 1
                    }
                }
            }
            if controller.isFinished { break }

            let tNow = now - epoch
            if controller.transitions != lastTransitions {
                lastTransitions = controller.transitions
                actionAt = now + max(0.2, user.reaction + 0.15 * random.gaussian())
            }
            // A hint is what makes a person try again: they reposition, hold the pose more clearly, and wait.
            if controller.hints.count != hintsSeen {
                hintsSeen = controller.hints.count
                if actionAt == nil, { switch controller.step { case .showHand, .calibrate, .enroll: return true; default: return false } }() { actionAt = now + max(0.3, user.reaction) }
            }
            guard let at = actionAt, now >= at else { continue }
            actionAt = nil
            switch controller.step {
            case .camera, .finished: break
            case .showHand:
                visible = true
                let target = Point(0.5, 0.5)
                act(at: tNow) { $0.go(pose: .point, to: palm(target), over: 0.9) }
                lastDisplayTarget = target
            case .calibrate(let index):
                let target = controller.plan.targets[index].position
                // People point near a target, not exactly at it.
                let meant = Point(min(1, max(0, target.x + 0.012 * random.gaussian())), min(1, max(0, target.y + 0.012 * random.gaussian())))
                let travel = travelTime(to: target)
                act(at: tNow) { $0.go(pose: .point, to: palm(meant), over: travel) }
                lastDisplayTarget = target
            case .enroll(let pose):
                let blend: HandPoseBlend
                switch pose {
                case .point: blend = .point
                case .palm: blend = .palm
                case .fist: blend = .fist
                case .pinch: blend = .pinch
                }
                act(at: tNow) { $0.go(pose: blend, over: 0.3) }
            case .practice:
                practiceAttempts += 1
                if practiceAttempts > 3 { controller.skipPractice(at: now); break }
                let centre = Point(0.5, 0.5)
                act(at: tNow) {
                    $0.go(pose: .point, to: palm(centre), over: practiceAttempts == 1 ? 0.8 : 0.3)
                    $0.hold(1.3)
                    $0.pose(.palm, hold: 0.7)
                }
                lastDisplayTarget = centre
                // If no click came, the person tries again.
                actionAt = now + 3.2
            case .permissions:
                visible = false
                permissionGrantAt = now + user.accessibilityPermissionSeconds
            }
        }
        let seconds = (controller.finishedAt ?? sensor.time + epoch) - epoch
        let permissionWaits = controller.isFinished ? user.cameraPermissionSeconds + user.accessibilityPermissionSeconds : 0
        return OnboardingOutcome(completed: controller.isFinished, seconds: seconds, activeSeconds: max(0, seconds - permissionWaits),
                                 calibration: controller.calibration, profile: controller.profile, targets: controller.plan.targets.count,
                                 fitRMS: controller.calibrationFit?.rms, retries: controller.retries, hints: controller.hints.count,
                                 practiceSkipped: controller.skippedPractice, log: log, captures: controller.capturedPoints, lighting: sensor.lighting)
    }
}
