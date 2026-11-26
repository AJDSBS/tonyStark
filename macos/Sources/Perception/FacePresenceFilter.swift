import Foundation

/// Smooths face-tracker results into the `FacePresence` signal. Presence turns on once the smoothed confidence
/// passes `enter` and off once it falls below `exit`, so one missed frame or one doubtful frame does not flip it.
/// Readings older than `staleAfter` count as absent, so a stopped camera never leaves a face "present".
///
/// Records arrive on the camera's queue and are read from anywhere, so it is locked.
public final class FacePresenceFilter: FacePresenceProviding, @unchecked Sendable {
    public let enter: Double
    public let exit: Double
    public let timeConstant: Double
    public let staleAfter: Double
    private let lock = NSLock()
    private var smoothed = 0.0
    private var present = false
    private var lastTime: Double?
    private var history: [FacePresence] = []

    public init(enter: Double = 0.5, exit: Double = 0.25, timeConstant: Double = 0.2, staleAfter: Double = 0.6) {
        self.enter = enter; self.exit = exit; self.timeConstant = timeConstant; self.staleAfter = staleAfter
    }

    /// One face-tracker result: the estimate, or nil when the frame had no usable face.
    public func record(_ estimate: FaceEstimate?, at time: Double) {
        lock.lock(); defer { lock.unlock() }
        if let last = lastTime, time <= last { return }
        let observed = estimate?.confidence ?? 0
        if let last = lastTime, time - last < staleAfter {
            smoothed += (observed - smoothed) * (1 - exp(-(time - last) / timeConstant))
        } else {
            smoothed = observed * (1 - exp(-0.1 / timeConstant))
            present = false
        }
        lastTime = time
        if present { present = smoothed >= exit } else { present = smoothed >= enter }
        history.append(FacePresence(present: present, confidence: min(1, max(0, smoothed)), timestamp: time))
        if history.count > 64 { history.removeFirst(history.count - 64) }
    }

    public func presence(at time: Double) -> FacePresence {
        lock.lock(); defer { lock.unlock() }
        guard let reading = history.last(where: { $0.timestamp <= time }), time - reading.timestamp <= staleAfter else {
            return .absent(at: time)
        }
        return reading
    }
}
