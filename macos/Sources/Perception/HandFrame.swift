import Foundation
import Diagnostics

/// The model's left/right label for a hand. MediaPipe reports it for the
/// unmirrored sensor frame the app feeds it, so it is the camera's view, not
/// necessarily the user's own left or right hand.
public enum Handedness: UInt8, Equatable {
    case unknown = 0, left = 1, right = 2
}

public struct TrackedHand: Equatable {
    public static let jointNames = ["wrist", "thumbCMC", "thumbMP", "thumbIP", "thumbTip",
        "indexMCP", "indexPIP", "indexDIP", "indexTip", "middleMCP", "middlePIP", "middleDIP", "middleTip",
        "ringMCP", "ringPIP", "ringDIP", "ringTip", "littleMCP", "littlePIP", "littleDIP", "littleTip"]

    /// Mirrored image coordinates in 0...1; joints outside the frame are absent.
    public let image: [String: Point]
    /// Metric hand-centered 3D landmarks.
    public let world: [String: Point3D]
    public let handedness: Handedness

    public init(image: [String: Point], world: [String: Point3D], handedness: Handedness = .unknown) {
        self.image = image; self.world = world; self.handedness = handedness
    }
}

/// One tracker result for one camera frame: the unit Perception hands to Gestures,
/// records to disk, and replays.
public struct HandFrame: Equatable {
    /// Which camera produced the frame. Calibrations are matched on this.
    public let source: String
    /// Monotonic capture time in seconds.
    public let time: Double
    /// Image width over height, for aspect-correct distances.
    public let aspectRatio: Double
    public let hands: [TrackedHand]
    /// Stage timestamps; not part of the recorded format.
    public var timing: FrameTiming
    /// How the frame was lit, when the camera layer measured it; not part of the recorded format.
    public var light: LightStats?

    public init(source: String, time: Double, aspectRatio: Double, hands: [TrackedHand], timing: FrameTiming? = nil,
                light: LightStats? = nil) {
        self.source = source; self.time = time; self.aspectRatio = aspectRatio; self.hands = hands
        self.timing = timing ?? FrameTiming(captured: time)
        self.light = light
    }

    public static func == (a: HandFrame, b: HandFrame) -> Bool {
        a.source == b.source && a.time == b.time && a.aspectRatio == b.aspectRatio && a.hands == b.hands
    }
}
