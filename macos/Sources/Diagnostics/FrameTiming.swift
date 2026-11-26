import Foundation

/// Monotonic seconds, the clock every pipeline stage stamps with.
public enum MonotonicClock {
    public static func now() -> Double { ProcessInfo.processInfo.systemUptime }
}

/// Per-frame timestamps taken at each pipeline stage, in monotonic seconds.
/// A stage the frame never reached stays nil. `captured` is when the camera
/// handed over the buffer, so every later stamp measures delay since the hand moved.
public struct FrameTiming: Codable, Equatable {
    public var captured: Double
    public var inferenceStarted: Double?
    public var inferenceFinished: Double?
    public var gestureStarted: Double?
    public var gestureFinished: Double?
    /// When the last command this frame produced was handed to the actions layer.
    public var actionDispatched: Double?

    public init(captured: Double) { self.captured = captured }

    public var inference: Double? { delta(inferenceStarted, inferenceFinished) }
    /// Time between inference finishing and the gesture stage picking the frame up.
    public var queueing: Double? { delta(inferenceFinished, gestureStarted) }
    public var gesture: Double? { delta(gestureStarted, gestureFinished) }
    /// Capture to action dispatch. Only frames that caused a command have one.
    public var motionToAction: Double? { delta(captured, actionDispatched) }

    private func delta(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b else { return nil }
        return max(0, b - a)
    }
}
