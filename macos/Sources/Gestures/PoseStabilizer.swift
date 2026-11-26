import Foundation

/// Holds a hand's pose steady through the one- and two-frame misreads that poor light and fast motion cause.
/// A new pose replaces the stable one only after it has persisted for `hold` seconds, and a frame where the
/// hand could not be classified repeats the last result for up to `gapFill` seconds. The aim point is always
/// the current frame's, so the cursor never lags. With both at zero it passes every sample through unchanged.
public struct PoseStabilizer {
    public var hold = 0.0
    public var gapFill = 0.0
    private var stablePose: Pose?
    private var candidate: Pose?
    private var candidateSince = 0.0
    private var last: HandSample?
    private var lastSeen = 0.0

    public init() {}

    public mutating func reset() { self = PoseStabilizer(hold: hold, gapFill: gapFill) }

    private init(hold: Double, gapFill: Double) { self.hold = hold; self.gapFill = gapFill }

    public mutating func update(_ sample: HandSample?, at now: Double) -> HandSample? {
        guard hold > 0 || gapFill > 0 else { last = sample; stablePose = sample?.pose; return sample }
        guard let sample else {
            // Not a stable hand any more once the gap outlasts the allowance.
            if let last, now - lastSeen <= gapFill { return last }
            stablePose = nil; candidate = nil; last = nil
            return nil
        }
        lastSeen = now
        defer { last = sample }
        guard let stable = stablePose, sample.pose != stable else {
            stablePose = sample.pose; candidate = nil
            return sample
        }
        if candidate != sample.pose { candidate = sample.pose; candidateSince = now }
        if now - candidateSince >= hold {
            stablePose = sample.pose; candidate = nil
            return sample
        }
        return HandSample(pose: stable, aim: sample.aim, anchor: sample.anchor)
    }
}
