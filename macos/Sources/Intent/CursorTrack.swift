import Foundation
import Gestures

/// The newest cursor sample from the tracker, shared with a display-rate renderer. The tracker
/// delivers 25 to 60 samples per second; the screen refreshes at up to 120. The renderer asks
/// where the cursor should be at the moment of the refresh and gets the latest sample carried
/// forward along its velocity, capped so a late or missing frame cannot throw it off.
///
/// Safe to update from the camera queue and read from a display link thread.
public final class CursorTrack: @unchecked Sendable {
    private struct Sample {
        var position: CGPoint
        var velocity: CGPoint
        var deceleration: Double
        var leadLimit: Double
        var lag: Double
        var time: Double
    }

    private let lock = NSLock()
    private var sample: Sample?
    private var prediction: PredictionConfig

    public init(prediction: PredictionConfig = CursorSmoothingConfig.standard.prediction) { self.prediction = prediction }

    public func configure(_ prediction: PredictionConfig) {
        lock.lock(); defer { lock.unlock() }
        self.prediction = prediction
    }

    /// `velocity` is points per second already gated for look-ahead and `deceleration` is points per
    /// second squared; `leadLimit` is the farthest to look ahead, in points; `time` is when the camera captured the frame, in the same clock the renderer reads.
    public func update(position: CGPoint, velocity: CGPoint, deceleration: Double = 0, leadLimit: Double = .infinity,
                       lag: Double, at time: Double) {
        lock.lock(); defer { lock.unlock() }
        sample = Sample(position: position, velocity: velocity, deceleration: deceleration, leadLimit: leadLimit, lag: lag, time: time)
    }

    /// Forget the cursor: aiming stopped, so nothing should be drawn or moved.
    public func clear() {
        lock.lock(); defer { lock.unlock() }
        sample = nil
    }

    public var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return sample != nil
    }

    /// Where to draw the cursor at `time`, or nil when nothing is being aimed. A sample older than `maxAge`
    /// seconds is a hand that left or a stalled camera, so it counts as nothing aimed.
    public func position(at time: Double, maxAge: Double = .infinity) -> CGPoint? {
        lock.lock(); let s = sample, p = prediction; lock.unlock()
        guard let s, time - s.time <= maxAge else { return nil }
        guard p.enabled else { return s.position }
        let horizon = min(p.maxHorizon, max(0, time - s.time) + s.lag)
        let speed = hypot(s.velocity.x, s.velocity.y)
        guard speed > 0 else { return s.position }
        // A hand that is slowing would come to rest after speed / deceleration, so the look-ahead stops there.
        var distance = speed * horizon
        if s.deceleration > 0 {
            let stopTime = speed / s.deceleration
            distance = horizon >= stopTime ? speed * stopTime / 2 : speed * horizon - s.deceleration * horizon * horizon / 2
        }
        distance = min(distance, p.maxLead, s.leadLimit)
        return CGPoint(x: s.position.x + s.velocity.x / speed * distance, y: s.position.y + s.velocity.y / speed * distance)
    }
}
