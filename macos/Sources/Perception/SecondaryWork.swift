import Foundation

/// Decides when a slower, less urgent model (the face tracker) may run on the same latest-frame worker as the
/// hand tracker without delaying the cursor.
///
/// The worker runs it only after the hand result for a frame has been handed on, so a hand result never waits
/// for it. It is also skipped while a newer camera frame is already waiting, because running it then would
/// delay that frame's hand result by a whole face inference. If skipping has gone on for `starvation`
/// intervals, it runs anyway, so presence and depth never go stale on a saturated worker.
public struct SecondaryWorkThrottle: Equatable {
    /// Seconds between runs; 1/12 runs the face at 12 Hz.
    public var interval: Double
    public var starvation: Double
    public private(set) var lastRun: Double?

    public init(interval: Double = 1.0 / 12, starvation: Double = 3) {
        self.interval = interval; self.starvation = starvation
    }

    public func isDue(at now: Double) -> Bool {
        guard let lastRun else { return true }
        return now - lastRun >= interval
    }

    /// Whether to run now; records the run when it says yes.
    public mutating func shouldRun(at now: Double, newerFrameWaiting: Bool) -> Bool {
        guard isDue(at: now) else { return false }
        let starved = lastRun.map { now - $0 >= interval * starvation } ?? false
        guard !newerFrameWaiting || starved else { return false }
        lastRun = now
        return true
    }

    public mutating func reset() { lastRun = nil }
}
