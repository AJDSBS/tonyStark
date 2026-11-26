import Foundation

/// Watches for signs that the spatial calibration no longer matches the world, so the app can offer to recalibrate
/// instead of silently pointing wrong. Moving the user's chair is not one of them: the model is in the camera frame
/// and follows the eye. Moving the camera or a screen, or changing what the face looks like, is.
///
/// - Spot checks: the user points at a single target (a menu item, a setup dot) and the angle between the ray and the
///   target is the residual. When the median of the last three exceeds `driftDegrees`, the calibration has drifted.
///   Three, because one check far from where the user calibrated can miss by several degrees on its own.
/// - Missing screens: in ray mode, a pointing hand whose ray passes beside every screen for most of
///   `missWindow` seconds suggests a camera or monitor moved (or a screen that was never calibrated).
/// - Face scale: the learned interocular distance moving more than `faceScaleChange` from the calibrated one means the
///   eye scale no longer applies (glasses on or off, a different person).
///
/// A raised reason stays raised until `reset()`, which the app calls after recalibrating or dismissing.
<<<<<<< HEAD
=======
///
/// The thresholds are conservative, because a false hint is a nag: in the spatial bench a spot-check median of 2.5°
/// fired in 4 of 48 runs whose calibration was fine (one check can miss by 3–4° on its own), so it is 5°. That
/// catches a calibration that is grossly wrong, not a gently knocked camera: a webcam turned by 4° on the screen it
/// sits on turns every ray about a point on that screen, which moves the cursor by only about a degree, inside
/// spot-check noise. The app does not show a recalibration hint from this monitor yet.
>>>>>>> origin/capy/phase-4-any-screen
public struct RecalibrationMonitor: Equatable {
    public enum Reason: Equatable {
        case spotCheckDrift(degrees: Double)
        case raysMissScreens(fraction: Double)
        case faceScaleChanged(percent: Double)
    }

    public var driftDegrees: Double
    public var missWindow: Double
    public var missFraction: Double
    public var minimumMissFrames: Int
    public var faceScaleChange: Double
    public private(set) var reason: Reason?
    private var spotChecks: [Double] = []
    private var pointing: [(time: Double, hit: Bool)] = []

<<<<<<< HEAD
    public init(driftDegrees: Double = 2.5, missWindow: Double = 5, missFraction: Double = 0.6, minimumMissFrames: Int = 60,
=======
    public init(driftDegrees: Double = 5, missWindow: Double = 5, missFraction: Double = 0.6, minimumMissFrames: Int = 60,
>>>>>>> origin/capy/phase-4-any-screen
                faceScaleChange: Double = 0.06) {
        self.driftDegrees = driftDegrees; self.missWindow = missWindow; self.missFraction = missFraction
        self.minimumMissFrames = minimumMissFrames; self.faceScaleChange = faceScaleChange
    }

    public static func == (a: RecalibrationMonitor, b: RecalibrationMonitor) -> Bool {
        a.reason == b.reason && a.spotChecks == b.spotChecks && a.pointing.count == b.pointing.count
    }

    public var needsRecalibration: Bool { reason != nil }

    public mutating func recordSpotCheck(residualDegrees: Double) {
        spotChecks.append(residualDegrees)
        if spotChecks.count > 3 { spotChecks.removeFirst() }
        if reason == nil, spotChecks.count >= 3, let median = LinearAlgebra.median(spotChecks), median > driftDegrees {
            reason = .spotCheckDrift(degrees: median)
        }
    }

    /// One ray-mode frame with a pointing hand: whether the ray met a screen.
    public mutating func recordPointing(onScreen: Bool, at time: Double) {
        pointing.append((time, onScreen))
        pointing.removeAll { time - $0.time > missWindow }
        guard reason == nil, pointing.count >= minimumMissFrames, let first = pointing.first, time - first.time >= missWindow * 0.6 else { return }
        let missed = Double(pointing.filter { !$0.hit }.count) / Double(pointing.count)
        if missed > missFraction { reason = .raysMissScreens(fraction: missed) }
    }

    public mutating func recordInterocular(currentMM: Double, calibratedMM: Double) {
        let change = abs(currentMM / calibratedMM - 1)
        if reason == nil, change > faceScaleChange { reason = .faceScaleChanged(percent: change * 100) }
    }

    public mutating func reset() { reason = nil; spotChecks.removeAll(); pointing.removeAll() }
}
