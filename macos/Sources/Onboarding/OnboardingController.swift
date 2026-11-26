import Foundation
import Gestures
import Perception

/// What the onboarding flow sees of each camera frame.
public struct OnboardingInput {
    public var time: Double
    /// Raw measurements of the single visible hand, or nil with none or several.
    public var features: PoseFeatures?
    /// Where the index fingertip is in the image.
    public var aim: Point?
    /// How the frame was lit, when it was measured.
    public var light: LightStats?

    public init(time: Double, features: PoseFeatures?, aim: Point?, light: LightStats? = nil) {
        self.time = time; self.features = features; self.aim = aim; self.light = light
    }
}

public enum OnboardingStep: Equatable {
    /// Waiting for the camera to deliver its first frame (the system's permission prompt happens here).
    case camera
    case showHand
    /// Capture target `index` of the plan.
    case calibrate(Int)
    case enroll(EnrollmentPose)
    /// Point at the circle and open the palm to click it.
    case practice
    /// Waiting for window-control permission, which only the system can grant.
    case permissions
    case finished
}

/// What to show the user right now.
public struct OnboardingPrompt: Equatable {
    public var title: String
    public var detail: String
    /// The step's position in the whole flow, for a progress bar.
    public var progress: Double
    /// The calibration target to draw, as fractions of the display.
    public var target: Point?
}

/// Guides a new user from a camera that has just started to a calibrated, personalized, practiced setup, and
/// decides on its own when each step is done: a pointing hand held still captures a target, a held pose is enrolled,
/// no key needs pressing. It has no camera or screen of its own; the app (or the simulation) feeds it frames
/// and host events and draws its prompt. Everything it learns is in `calibration` and `profile`.
public final class OnboardingController {
    public private(set) var step = OnboardingStep.camera
    public let plan: CalibrationPlan
    public private(set) var calibration: Calibration?
    public private(set) var calibrationFit: CalibrationFit?
    /// The personal profile fitted from the enrollment poses; the standard one until enrollment finishes.
    public private(set) var profile = PersonalPoseProfile.standard
    public private(set) var startedAt: Double
    public private(set) var finishedAt: Double?
    /// Hints the user has needed so far, for the log and for tests.
    public private(set) var hints: [String] = []
    /// Captures the user had to redo, by cause.
    public private(set) var retries = 0
    public private(set) var skippedPractice = false
    /// Counts every change of step, so a caller can tell a step that repeats (a recapture) from one that has not moved.
    public private(set) var transitions = 0

    private var lighting = LightingMonitor()
    private var captures: [Point?]
    private var recaptured = 0
    private var enrollment = PoseEnrollment()
    private var frames: [(t: Double, features: PoseFeatures, aim: Point)] = []
    private var stepStartedAt: Double
    /// Where the fingertip was when the step began; a target is only captured once the hand has left this spot.
    private var restingAim: Point?
    private var lastAim: Point?
    private var lastHintAt = 0.0
    private var enrollmentOrder: [EnrollmentPose] = [.palm, .fist, .pinch]
    private var permissionsAlreadyGranted = false

    /// How long the user may take on one step before a hint appears and then again.
    static let hintAfter = 6.0

    /// `plan` replaces the one chosen for the display, for comparing plans.
    public init(display: DisplayGeometry, now: Double, plan: CalibrationPlan? = nil) {
        self.plan = plan ?? CalibrationPlan.make(for: display)
        captures = Array(repeating: nil, count: self.plan.targets.count)
        startedAt = now; stepStartedAt = now
    }

    public var isFinished: Bool { step == .finished }
    /// Where the fingertip was for each target of the plan, in order; nil for one not yet captured.
    public var capturedPoints: [Point?] { captures }
    /// What to tell the user about the light, when it is poor enough to matter.
    public var lightingAdvice: String? { lighting.assessment.score < 0.5 ? lighting.assessment.advice : nil }
    public var elapsed: Double { (finishedAt ?? lastTime) - startedAt }
    private var lastTime = 0.0

    // MARK: Host events

    public func cameraReady(at now: Double) {
        guard step == .camera else { return }
        advance(to: .showHand, at: now)
    }

    public func practiceClicked(at now: Double) {
        guard step == .practice else { return }
        advance(to: .permissions, at: now)
    }

    /// The user chose to carry on without practicing.
    public func skipPractice(at now: Double) {
        guard step == .practice else { return }
        skippedPractice = true
        advance(to: .permissions, at: now)
    }

    public func permissionsGranted(at now: Double) {
        permissionsAlreadyGranted = true
        if step == .permissions { advance(to: .finished, at: now) }
    }

    // MARK: Frames

    public func update(_ input: OnboardingInput) {
        lastTime = input.time
        defer { if let aim = input.aim { lastAim = aim } }
        lighting.update(input.light, at: input.time)
        switch step {
        case .camera, .practice, .permissions, .finished: break
        case .showHand: watchForPointing(input)
        case .calibrate(let index): captureTarget(index, input)
        case .enroll(let pose): enroll(pose, input)
        }
        if step != .finished, input.time - stepStartedAt > Self.hintAfter, input.time - lastHintAt > Self.hintAfter,
           let hint = lightingAdvice ?? hint() {
            hints.append(hint); lastHintAt = input.time
        }
    }

    private func advance(to next: OnboardingStep, at now: Double) {
        step = next; stepStartedAt = now; lastHintAt = now; frames.removeAll(); transitions += 1; restingAim = lastAim
        if next == .finished { finishedAt = now }
        if next == .permissions, permissionsAlreadyGranted { advance(to: .finished, at: now) }
    }

    /// A finger folded or straight the way the shipped thresholds expect would let the pose classifier do this,
    /// but before enrollment it cannot be trusted, so structure is measured directly: one finger clearly longer
    /// in reach than the other three.
    static func looksLikePointing(_ f: PoseFeatures) -> Bool {
        f.reach[0] - max(f.reach[1], f.reach[2], f.reach[3]) >= 0.25
    }

    private func watchForPointing(_ input: OnboardingInput) {
        guard let f = input.features, input.aim != nil, Self.looksLikePointing(f) else { frames.removeAll(); return }
        frames.append((input.time, f, input.aim!))
        frames.removeAll { input.time - $0.t > 0.5 }
        guard frames.count >= 6, let first = frames.first, input.time - first.t >= 0.4 else { return }
        // Steady, so the hand is not still on its way up when the first target appears.
        let xs = frames.map(\.aim.x), ys = frames.map(\.aim.y)
        guard (xs.max()! - xs.min()!) < 0.03, (ys.max()! - ys.min()!) < 0.03 else { return }
        advance(to: .calibrate(0), at: input.time)
    }

    private func captureTarget(_ index: Int, _ input: OnboardingInput) {
        // A frame the tracker misreads is skipped, not held against the user: poor light misreads one in several.
        frames.removeAll { input.time - $0.t > 0.8 }
        guard let f = input.features, let aim = input.aim, Self.looksLikePointing(f) else { return }
        frames.append((input.time, f, aim))
        // The hand must have had time to get to the new target, and must be still on it.
        guard input.time - stepStartedAt >= 0.5, frames.count >= 8, let first = frames.first, input.time - first.t >= 0.5 else { return }
        let xs = frames.map(\.aim.x).sorted(), ys = frames.map(\.aim.y).sorted()
        let median = Point(xs[xs.count / 2], ys[ys.count / 2])
        // One stray frame (a tracker glitch, a tremor's peak) does not make a hand unsteady; most of them must agree.
        guard frames.filter({ $0.aim.distance(to: median) < 0.045 }).count * 10 >= frames.count * 8 else { return }
        // A hand still where it was when the target appeared has not gone to the target yet.
        if let resting = restingAim, resting.distance(to: median) < 0.05 { return }
        captures[index] = median
        for frame in frames { enrollment.add(frame.features, as: .point) }
        let next = captures.firstIndex { $0 == nil }
        if let next { advance(to: .calibrate(next), at: input.time); return }
        finishCalibration(at: input.time)
    }

    private func finishCalibration(at now: Double) {
        guard let fit = plan.fit(captures.compactMap { $0 }) else {
            // A fold or a row of points: start over with a clear instruction.
            captures = Array(repeating: nil, count: plan.targets.count); retries += 1
            hints.append("Those positions were too close together. Reach toward each corner of the screen."); advance(to: .calibrate(0), at: now)
            return
        }
        if let again = plan.recapture(fit), recaptured < 2 {
            recaptured += 1; retries += 1; captures[again] = nil
            hints.append("One target did not line up with the rest; let's do it again.")
            advance(to: .calibrate(again), at: now)
            // The hand is already at that target and is asked to point there again, so it has nowhere new to go.
            restingAim = nil
            return
        }
        calibrationFit = fit; calibration = fit.calibration
        if let first = enrollmentOrder.first { advance(to: .enroll(first), at: now) }
    }

    private func enroll(_ pose: EnrollmentPose, _ input: OnboardingInput) {
        guard let f = input.features else { frames.removeAll(); return }
        frames.append((input.time, f, input.aim ?? Point(0, 0)))
        frames.removeAll { input.time - $0.t > 0.8 }
        guard input.time - stepStartedAt >= 0.6, frames.count >= 8, let first = frames.first, input.time - first.t >= 0.6 else { return }
        // Steady, and in this pose rather than the last one.
        for finger in 0..<4 {
            // The middle of the readings, so one noisy frame in poor light does not stop a steady hand.
            let reaches = frames.map { $0.features.reach[finger] }.sorted()
            guard reaches[reaches.count * 85 / 100] - reaches[reaches.count * 15 / 100] < 0.3 else { return }
        }
        guard matches(pose, frames.map(\.features)) else { return }
        for frame in frames { enrollment.add(frame.features, as: pose) }
        guard let position = enrollmentOrder.firstIndex(of: pose) else { return }
        if position + 1 < enrollmentOrder.count {
            advance(to: .enroll(enrollmentOrder[position + 1]), at: input.time)
        } else {
            profile = enrollment.fit()
            advance(to: .practice, at: input.time)
        }
    }

    /// Whether the measurements look like the pose that was asked for, judged against the same user's pointing
    /// hand so that a hand that cannot fully open or close is still recognised.
    private func matches(_ pose: EnrollmentPose, _ features: [PoseFeatures]) -> Bool {
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let reach = (0..<4).map { finger in median(features.map { $0.reach[finger] }) }
        let pointing = enrollment.medianReach(of: .point)
        switch pose {
        case .point: return true
        case .palm:
            // The three fingers that were folded for pointing are now out.
            return (1..<4).allSatisfy { reach[$0] - pointing[$0] >= 0.25 }
        case .fist:
            // The index finger that was out for pointing is now folded like the rest.
            return reach[0] <= pointing[0] - 0.25 && (1..<4).allSatisfy { reach[$0] <= pointing[$0] + 0.3 }
        case .pinch:
            return median(features.map(\.thumbIndex)) < 0.8 && median(features.map(\.thumbMiddle)) < 0.8 && features.allSatisfy(\.tipsLifted)
        }
    }

    // MARK: Prompts

    private func hint() -> String? {
        switch step {
        case .showHand: return "Hold up one hand with your index finger out and the other fingers folded. Keep your wrist in view."
        case .calibrate: return "Keep pointing at the circle and hold still. Rest your elbow if your hand is tired."
        case .enroll(let pose): return "Hold: \(pose.prompt.lowercased()) and keep it steady."
        case .practice: return "Point at the circle until it follows, then open your palm."
        case .camera, .permissions, .finished: return nil
        }
    }

    public var prompt: OnboardingPrompt {
        let total = Double(plan.targets.count + enrollmentOrder.count + 4)
        func progress(_ done: Int) -> Double { Double(done) / total }
        switch step {
        case .camera:
            return OnboardingPrompt(title: "Starting your camera", detail: "If macOS asks to use the camera, choose Allow.", progress: 0, target: nil)
        case .showHand:
            return OnboardingPrompt(title: "Point at your screen", detail: "Hold up one hand, index finger out, other fingers folded.", progress: progress(1), target: nil)
        case .calibrate(let index):
            let target = plan.targets[index]
            return OnboardingPrompt(title: "Point at the circle (\(index + 1) of \(plan.targets.count))",
                                    detail: "Point at the \(target.name) of your screen and hold still. It captures by itself.",
                                    progress: progress(2 + index), target: target.position)
        case .enroll(let pose):
            let n = enrollmentOrder.firstIndex(of: pose) ?? 0
            return OnboardingPrompt(title: pose.prompt, detail: "Hold it steady for a second. This teaches Tony Stark how your hand moves.",
                                    progress: progress(2 + plan.targets.count + n), target: nil)
        case .practice:
            return OnboardingPrompt(title: "Try a click", detail: "Point at the circle, then open your palm.",
                                    progress: progress(2 + plan.targets.count + enrollmentOrder.count), target: Point(0.5, 0.5))
        case .permissions:
            return OnboardingPrompt(title: "Allow window control", detail: "Turn on Tony Stark under Privacy & Security, Accessibility.",
                                    progress: progress(3 + plan.targets.count + enrollmentOrder.count), target: nil)
        case .finished:
            return OnboardingPrompt(title: "You're ready", detail: "Point to aim, open your palm to click.", progress: 1, target: nil)
        }
    }
}
