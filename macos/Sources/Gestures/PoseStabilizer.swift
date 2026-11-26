import Foundation

/// Holds a hand's pose steady through the one- and two-frame misreads that poor light and fast motion cause.
/// A new pose replaces the stable one only after it has persisted for `hold` seconds, and a frame where the
/// hand could not be classified repeats the last result for up to `gapFill` seconds. While a misread is being
/// bridged the aim point stays where the last confident frame had it, because a finger that reads as folded for a
/// frame lies somewhere else. With both at zero it passes every sample through unchanged.
public struct PoseStabilizer {
    public var hold = 0.0
    public var gapFill = 0.0
    private var stablePose: Pose?
    private var candidate: Pose?
    private var candidateSince = 0.0
    private var last: HandSample?
    private var lastConfident: HandSample?
    private var lastSeen = 0.0

    public init() {}

    public mutating func reset() { self = PoseStabilizer(hold: hold, gapFill: gapFill) }

    private init(hold: Double, gapFill: Double) { self.hold = hold; self.gapFill = gapFill }

    public mutating func update(_ sample: HandSample?, at now: Double) -> HandSample? {
        guard hold > 0 || gapFill > 0 else { last = sample; stablePose = sample?.pose; lastConfident = sample; return sample }
        guard let sample else {
            // Not a stable hand any more once the gap outlasts the allowance.
            if let last, now - lastSeen <= gapFill { return last }
            stablePose = nil; candidate = nil; last = nil; lastConfident = nil
            return nil
        }
        lastSeen = now
        defer { last = sample }
        guard let stable = stablePose, sample.pose != stable else {
            stablePose = sample.pose; candidate = nil; lastConfident = sample
            return sample
        }
        if candidate != sample.pose { candidate = sample.pose; candidateSince = now }
        if now - candidateSince >= hold {
            stablePose = sample.pose; candidate = nil; lastConfident = sample
            return sample
        }
        guard let confident = lastConfident else { return HandSample(pose: stable, aim: sample.aim, anchor: sample.anchor) }
        return HandSample(pose: stable, aim: confident.aim, anchor: confident.anchor)
    }
}
