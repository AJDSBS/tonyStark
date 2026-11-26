import Foundation
import Perception

/// What a "where are your screens" calibration window shows and lets the user do. Phase 2's setup window hosts it;
/// the session below implements it, so any host (SwiftUI, AppKit, a test) can drive the same flow.
public protocol ScreenCalibrationViewModel: AnyObject {
    var phase: ScreenCalibrationSession.Phase { get }
    /// One sentence for the user.
    var instruction: String { get }
    /// The target to draw: a display and a normalized position on it (0...1 from the top-left).
    var target: (displayID: UInt32, position: Point)? { get }
    /// 0...1: how far through holding still on the current target.
    var holdProgress: Double { get }
    /// 0...1 through the whole calibration.
    var progress: Double { get }
    /// Called on the thread that feeds the session, after anything above changes.
    var onChange: (() -> Void)? { get set }
    func skipTarget()
    func cancel()
}

/// The calibration flow as a state machine. The user points at targets on each screen from their normal seat, then
/// moves their head about 20 cm to one side and points at a few again (the parallax that fixes how far away each
/// screen is). A capture happens on its own once the eye and the pointing ray have held still for `hold` seconds.
/// Then the solver runs. Feed it every frame with `observe`.
public final class ScreenCalibrationSession: ScreenCalibrationViewModel {
    public enum Phase: Equatable {
        case pointing(seat: Int, index: Int, count: Int)
        case moveHead
        case finished
        case failed(CalibrationFailure)
        case cancelled
    }

    public struct Configuration: Equatable {
        public var firstSeatTargets: [Point]
        public var secondSeatTargets: [Point]
        /// Seconds a target is shown before a capture may start, so the hand has time to get there.
        public var settle: Double
        public var hold: Double
        /// How far the fingertip may wander in the image during the hold, in pixels.
        public var maximumTipSpreadPixels: Double
        /// How far the eyes may wander across the image during the hold, in millimetres. Depth is left out: iris depth
        /// is noisy frame to frame, and the hold averages it.
        public var maximumEyeSpreadMM: Double
        /// Seconds before an uncaptured target is skipped.
        public var timeout: Double
        /// Seconds of the hand out of view on a target before the target moves 40 % of the way toward the screen's
        /// centre, where the camera is more likely to see a hand pointing at it. It moves at most twice.
        public var relocateAfter: Double
        public var headMoveMM: Double
        /// Seconds the first target waits, at most, for the face estimator to learn the user's eye spacing. Until then
        /// depth rests on the iris alone, several percent off and drifting, and samples taken across that change would
        /// disagree with each other.
        public var faceLearningLimit: Double

        public init(firstSeatTargets: [Point], secondSeatTargets: [Point], settle: Double, hold: Double, maximumTipSpreadPixels: Double,
                    maximumEyeSpreadMM: Double, timeout: Double, relocateAfter: Double, headMoveMM: Double, faceLearningLimit: Double = 15) {
            self.firstSeatTargets = firstSeatTargets; self.secondSeatTargets = secondSeatTargets; self.settle = settle; self.hold = hold
            self.maximumTipSpreadPixels = maximumTipSpreadPixels; self.maximumEyeSpreadMM = maximumEyeSpreadMM
            self.timeout = timeout; self.relocateAfter = relocateAfter; self.headMoveMM = headMoveMM
            self.faceLearningLimit = faceLearningLimit
        }

        public static let standard = Configuration(
            firstSeatTargets: [Point(0.1, 0.1), Point(0.9, 0.1), Point(0.9, 0.9), Point(0.1, 0.9), Point(0.5, 0.5)],
            secondSeatTargets: [Point(0.1, 0.1), Point(0.9, 0.1), Point(0.9, 0.9), Point(0.1, 0.9), Point(0.5, 0.5)],
            settle: 0.8, hold: 0.6, maximumTipSpreadPixels: 8, maximumEyeSpreadMM: 20, timeout: 12, relocateAfter: 3, headMoveMM: 120)
    }

    private struct Step { let seat: Int; let displayID: UInt32; var target: Point }
    private struct Reading { let time: Double; let left: Vec3; let right: Vec3; let tip: Vec3; let image: Point }

    public let screens: [CalibrationScreen]
    public let cameraID: String
    public let intrinsics: CameraIntrinsics
    public let configuration: Configuration
    public private(set) var phase: Phase
    public private(set) var samples: [CalibrationSample] = []
    public private(set) var skipped = 0
    public private(set) var solution: CalibrationSolution?
    public private(set) var holdProgress = 0.0
    public var onChange: (() -> Void)?
    private var steps: [Step]
    private var relocations = 0
    private var index = 0
    private var shownAt: Double?
    private var readings: [Reading] = []
    private var stillSince: Double?
    private var firstFaceAt: Double?
    private var lastTime = 0.0
    private var blocked: [Blocker: Int] = [:]
    private var recentBlock: (blocker: Blocker, since: Double)?

    /// Why a target is not being captured, for the hint and for diagnostics.
    public enum Blocker: String, CaseIterable {
        case noFace = "Keep your face in the camera's view."
        case noHand = "Keep your pointing hand in the camera's view."
        case notPointing = "Point with one finger, the other fingers folded."
        case moving = "Hold still on the target."
        case learningFace = "Look at the screen for a few seconds while your eyes are measured."
    }

    /// A hint once something has blocked the capture for a second.
    public var hint: String? {
        guard case .pointing = phase, let recentBlock, lastTime - recentBlock.since >= 1 else { return nil }
        return recentBlock.blocker.rawValue
    }

    /// Frames each blocker cost, for logs and the simulation.
    public var diagnostics: String {
        "captured \(samples.count), skipped \(skipped); " + Blocker.allCases.map { "\($0): \(blocked[$0] ?? 0)" }.joined(separator: ", ")
    }

    private func block(_ blocker: Blocker, at time: Double) {
        blocked[blocker, default: 0] += 1
        if recentBlock?.blocker != blocker { recentBlock = (blocker, time) }
    }

    public init(screens: [CalibrationScreen], cameraID: String, intrinsics: CameraIntrinsics, configuration: Configuration = .standard) {
        self.screens = screens; self.cameraID = cameraID; self.intrinsics = intrinsics; self.configuration = configuration
        steps = screens.flatMap { s in configuration.firstSeatTargets.map { Step(seat: 0, displayID: s.displayID, target: $0) } } +
            screens.flatMap { s in configuration.secondSeatTargets.map { Step(seat: 1, displayID: s.displayID, target: $0) } }
        phase = .pointing(seat: 0, index: 0, count: steps.count)
    }

    public var target: (displayID: UInt32, position: Point)? {
        guard case .pointing = phase else { return nil }
        return (steps[index].displayID, steps[index].target)
    }

    public var progress: Double {
        switch phase {
        case .pointing, .moveHead: return Double(index) / Double(max(1, steps.count))
        case .finished: return 1
        case .failed, .cancelled: return 0
        }
    }

    public var instruction: String {
        switch phase {
        case .pointing(let seat, _, _):
            let name = steps[index].target == Point(0.5, 0.5) ? "the centre target" : "the corner target"
            return seat == 0 ? "Point at \(name) with one finger, sighting along it, and hold still."
                : "From here, point at \(name) again and hold still."
        case .moveHead: return "Shift your head about 20 cm to one side (lean or slide your chair), then keep still."
        case .finished: return "Screens placed. Pointing now follows your eyes, so you can move your chair."
        case .failed(let failure): return Self.describe(failure)
        case .cancelled: return "Screen calibration cancelled."
        }
    }

    public static func describe(_ failure: CalibrationFailure) -> String {
        switch failure {
        case .notEnoughSamples: return "Too few targets were captured on one screen. Try again with your face and pointing hand in view."
        case .needsSecondSeat: return "Move your head further to one side for the second round, so the distance to the screens can be measured."
        case .didNotConverge, .implausibleGeometry, .implausibleUserScale: return "The targets did not add up to a screen. Try again, pointing carefully at each one."
        case .residualTooLarge(let degrees): return String(format: "Pointing varied by %.1f° between targets. Try again in steadier light, holding still on each target.", degrees)
        }
    }

    public func cancel() { phase = .cancelled; onChange?() }

    public func skipTarget() {
        guard case .pointing = phase else { return }
        skipped += 1
        advance(at: lastTime)
    }

    private var firstSeatEye: Vec3? {
        let first = samples.filter { $0.seat == 0 }
        guard !first.isEmpty else { return nil }
        return first.map { Vec3.mix($0.leftEye, $0.rightEye, 0.5) }.reduce(Vec3.zero, +) / Double(first.count)
    }

    /// One frame of tracking.
    public func observe(time: Double, face: FaceEstimate?, hand: TrackedHand?, pointing: Bool) {
        lastTime = time
        switch phase {
        case .pointing: observePointing(time: time, face: face, hand: hand, pointing: pointing)
        case .moveHead: observeHeadMove(time: time, face: face)
        default: return
        }
    }

    private func observeHeadMove(time: Double, face: FaceEstimate?) {
        guard let face, face.confidence >= 0.35, let reference = firstSeatEye else { stillSince = nil; return }
        let eye = Vec3.mix(Vec3(face.leftEye), Vec3(face.rightEye), 0.5)
        guard eye.distance(to: reference) >= configuration.headMoveMM else { stillSince = nil; return }
        let since = stillSince ?? time
        stillSince = since
        if time - since >= 0.5 {
            stillSince = nil; shownAt = time
            phase = .pointing(seat: 1, index: index, count: steps.count)
            onChange?()
        }
    }

    private func observePointing(time: Double, face: FaceEstimate?, hand: TrackedHand?, pointing: Bool) {
        if let face, face.confidence >= 0.35 {
            let first = firstFaceAt ?? time
            firstFaceAt = first
            if face.depthSource == .iris, time - first < configuration.faceLearningLimit {
                block(.learningFace, at: time)
                shownAt = time; readings.removeAll(); setHold(0)
                return
            }
        }
        let shown = shownAt ?? time
        shownAt = shown
        if time - shown > configuration.timeout { skipped += 1; advance(at: time); return }
        guard time - shown >= configuration.settle else { return }
        let blocker: Blocker? = face == nil || face!.confidence < 0.35 ? .noFace : hand == nil ? .noHand : !pointing ? .notPointing : nil
        guard blocker == nil, let face, let hand, let tip = FingertipLocator.locate(hand, intrinsics: intrinsics) else {
            block(blocker ?? .noHand, at: time)
            readings.removeAll(); setHold(0)
            if let recentBlock, recentBlock.blocker == .noHand, time - recentBlock.since >= configuration.relocateAfter, relocations < 2 {
                let t = steps[index].target
                steps[index].target = Point(t.x + (0.5 - t.x) * 0.4, t.y + (0.5 - t.y) * 0.4)
                relocations += 1; self.recentBlock = (.noHand, time)
                onChange?()
            }
            return
        }
        readings.append(Reading(time: time, left: Vec3(face.leftEye), right: Vec3(face.rightEye), tip: tip.position, image: tip.image))
        readings.removeAll { time - $0.time > configuration.hold }
        let eyes = readings.map { Vec3.mix($0.left, $0.right, 0.5) }
        let meanEye = eyes.reduce(Vec3.zero, +) / Double(eyes.count)
        let eyeSpread = eyes.map { hypot($0.x - meanEye.x, $0.y - meanEye.y) }.max() ?? 0
        let tips = readings.map { intrinsics.sensorPixel(mirrored: $0.image) }
        let meanTip = Point(tips.map(\.x).reduce(0, +) / Double(tips.count), tips.map(\.y).reduce(0, +) / Double(tips.count))
        let tipSpread = tips.map { $0.distance(to: meanTip) }.max() ?? 0
        guard tipSpread <= configuration.maximumTipSpreadPixels, eyeSpread <= configuration.maximumEyeSpreadMM else {
            block(.moving, at: time)
            readings = [readings.last!]; setHold(0)
            return
        }
        recentBlock = nil
        let held = time - readings.first!.time
        setHold(min(1, held / configuration.hold))
        guard held >= configuration.hold * 0.95 else { return }
        let n = Double(readings.count)
        let step = steps[index]
        let image = readings.reduce(Point(0, 0)) { Point($0.x + $1.image.x / n, $0.y + $1.image.y / n) }
        samples.append(CalibrationSample(displayID: step.displayID, target: step.target,
                                         leftEye: readings.map(\.left).reduce(Vec3.zero, +) / n,
                                         rightEye: readings.map(\.right).reduce(Vec3.zero, +) / n,
                                         fingertip: readings.map(\.tip).reduce(Vec3.zero, +) / n,
                                         fingertipImage: image, seat: step.seat))
        advance(at: time)
    }

    private func setHold(_ value: Double) {
        guard value != holdProgress else { return }
        holdProgress = value
        onChange?()
    }

    private func advance(at time: Double) {
        readings.removeAll(); holdProgress = 0; shownAt = time; relocations = 0; recentBlock = nil
        index += 1
        if index >= steps.count {
            finish()
        } else if steps[index].seat != steps[index - 1].seat {
            if let short = screens.first(where: { screen in samples.filter { $0.displayID == screen.displayID }.count < 3 }) {
                phase = .failed(.notEnoughSamples(displayID: short.displayID))
            } else {
                phase = .moveHead
            }
        } else {
            phase = .pointing(seat: steps[index].seat, index: index, count: steps.count)
        }
        onChange?()
    }

    private func finish() {
        let spacing = LinearAlgebra.median(samples.map { $0.leftEye.distance(to: $0.rightEye) })
        switch ScreenCalibrationSolver.solve(screens: screens, samples: samples, cameraID: cameraID, intrinsics: intrinsics,
                                             interocularMM: spacing) {
        case .success(let solved): solution = solved; phase = .finished
        case .failure(let failure): phase = .failed(failure)
        }
    }
}
