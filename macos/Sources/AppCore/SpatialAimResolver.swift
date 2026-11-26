import Foundation
import Gestures
import Intent
import Perception
import Spatial

/// The spatial pointer as the engine's aim: the ray from the sighting eye through the fingertip to a calibrated screen, the air
/// trackpad when the screens are far, and the Phase 0 mapping of each screen while the face is lost. It also watches for signs
/// that the calibration no longer matches the room and keeps a one-target spot check.
public final class SpatialAimResolver: AimResolver {
    public let cameraID: String
    public private(set) var pointer: SpatialPointer
    public private(set) var monitor = RecalibrationMonitor()
    public private(set) var lastOutput: PointerOutput?
    /// Raised once, when the monitor first sees a reason to recalibrate.
    public var onRecalibrationNeeded: ((RecalibrationMonitor.Reason) -> Void)?
    /// Faces older than this at a frame do not place the eye; the pointer's own hold covers brief gaps.
    public var faceMaximumAge = 0.15

    private var face: FaceEstimate?
    private var faceFed: Double?
    private var spacing: [Double] = []
    private var lastSpacingCheck = 0.0
    private var spotCheck: SpotCheck?
    private var reported = false

    private struct SpotCheck {
        var displayID: UInt32
        var target: Point
        var residuals: [Double] = []
        var startedAt: Double?
        var finished: ((Double) -> Void)?
    }

    public init(model: SpatialModel, desktop: [UInt32: DesktopRect]? = nil, configuration: SpatialPointerConfiguration = .standard) {
        cameraID = model.cameraID
        pointer = SpatialPointer(model: model, desktop: desktop, configuration: configuration)
    }

    public var model: SpatialModel { pointer.model }
    public var mode: PointingMode? { pointer.mode }

    /// The face tracker's newest result. It is held for `faceMaximumAge` and fed to the pointer once.
    public func observe(face estimate: FaceEstimate?) {
        face = estimate
        guard let estimate else { return }
        let gap = Vec3(estimate.leftEye).distance(to: Vec3(estimate.rightEye))
        guard gap.isFinite, estimate.confidence >= 0.6 else { return }
        spacing.append(gap)
        if spacing.count > 90 { spacing.removeFirst(spacing.count - 90) }
        guard let calibrated = pointer.model.interocularMM, spacing.count >= 60, estimate.time - lastSpacingCheck >= 1,
              let median = LinearAlgebra.median(spacing) else { return }
        lastSpacingCheck = estimate.time
        monitor.recordInterocular(currentMM: median, calibratedMM: calibrated)
        raiseIfNeeded()
    }

    public func resolve(frame: HandFrame, handIndex: Int?) -> ResolvedAim? {
        var fresh: FaceEstimate?
        if let face, frame.time - face.time <= faceMaximumAge, face.time != faceFed { fresh = face; faceFed = face.time }
        let hand = handIndex.flatMap { frame.hands.indices.contains($0) ? frame.hands[$0] : nil }
        guard let output = pointer.update(time: frame.time, face: fresh, hand: hand, pointing: hand != nil) else {
            return nil
        }
        lastOutput = output
        if output.mode == .ray { monitor.recordPointing(onScreen: output.onScreen, at: frame.time) }
        recordSpotCheck(at: frame.time)
        raiseIfNeeded()
        guard let displayID = output.displayID, let bounds = pointer.desktop[displayID] else { return nil }
        let n = bounds.normalized(x: output.x, y: output.y)
        return ResolvedAim(displayID: displayID, position: Point(min(1, max(0, n.s)), min(1, max(0, n.t))), mode: output.mode.rawValue)
    }

    private func raiseIfNeeded() {
        guard !reported, let reason = monitor.reason else { return }
        reported = true
        onRecalibrationNeeded?(reason)
    }

    /// Clears the recalibration signal, after the user recalibrated or chose to ignore it.
    public func acknowledgeRecalibration() { monitor.reset(); reported = false }

    // MARK: Spot check

    /// The user points at `target` on a display and holds still; the angle between the ray and the target becomes one spot
    /// check, and three that disagree with the calibration raise the recalibration signal. `finished` gets the median residual.
    public func beginSpotCheck(displayID: UInt32, target: Point = Point(0.5, 0.5), finished: ((Double) -> Void)? = nil) {
        spotCheck = SpotCheck(displayID: displayID, target: target, finished: finished)
    }

    public var isSpotChecking: Bool { spotCheck != nil }

    private func recordSpotCheck(at time: Double) {
        guard var check = spotCheck, pointer.mode == .ray, let residual = pointer.residualDegrees(toward: check.target, on: check.displayID) else { return }
        let started = check.startedAt ?? time
        check.startedAt = started
        check.residuals.append(residual)
        spotCheck = check
        guard time - started >= 0.8, check.residuals.count >= 12, let median = LinearAlgebra.median(check.residuals) else { return }
        spotCheck = nil
        monitor.recordSpotCheck(residualDegrees: median)
        check.finished?(median)
    }
}
