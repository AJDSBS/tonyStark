import Foundation

/// Whether a person is in front of the screen, as seen by the face tracker. Voice commands use it as a second factor.
public struct FacePresence: Equatable, Sendable {
    public var present: Bool
    /// 0...1, how sure the face tracker is.
    public var confidence: Double
    /// Seconds, in the same clock as the camera frame that produced it.
    public var timestamp: Double

    public init(present: Bool, confidence: Double, timestamp: Double) {
        self.present = present; self.confidence = confidence; self.timestamp = timestamp
    }

    public static func absent(at timestamp: Double) -> FacePresence {
        FacePresence(present: false, confidence: 0, timestamp: timestamp)
    }
}

public protocol FacePresenceProviding: AnyObject {
    /// The newest presence reading at or before `time`; absent when no face has been seen recently.
    func presence(at time: Double) -> FacePresence
}
