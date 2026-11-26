import Foundation

/// The answer a hand gives to a question the Mac has asked, such as the confirm step of a risky spoken command.
public enum ConfirmAnswer: Equatable, Sendable {
    case confirmed
    case declined
}

/// Watches one hand for the answer to a pending question, following the grammar every other gesture follows: an open palm
/// opens (here, confirms) and a fist closes (here, declines). The pose has to be held, and it has to be made after the
/// question was asked: a palm that was already open when the question arrived, or a fist left over from the last
/// gesture, counts for nothing until the hand has changed to something else first.
public struct ConfirmGesture {
    /// Seconds an open palm is held to confirm, and a fist to decline, before the time scale.
    public var confirmHold = 0.6
    public var declineHold = 0.45
    /// Longest gap in the held pose that is bridged, so one misread frame does not restart the hold.
    public var gap = 0.2
    public var timeScale = 1.0

    public private(set) var isWaiting = false
    private var needsRelease: Set<Pose> = []
    private var run: (pose: Pose, since: Double, lastSeen: Double)?

    public init(timeScale: Double = 1) { self.timeScale = timeScale }

    /// Starts watching. `pose` is what the hand is doing now, so a pose already being held must be let go of first.
    public mutating func begin(currentPose pose: Pose?) {
        isWaiting = true
        run = nil
        needsRelease = pose.map { [.palm, .fist].contains($0) ? [$0] : [] } ?? []
    }

    public mutating func end() {
        isWaiting = false; run = nil; needsRelease = []
    }

    /// How far the pose being held is through its hold, 0...1, for a progress ring.
    public func progress(at time: Double) -> Double {
        guard let run, let needed = required(for: run.pose) else { return 0 }
        return min(1, max(0, (time - run.since) / needed))
    }

    private func required(for pose: Pose) -> Double? {
        switch pose {
        case .palm: return confirmHold * timeScale
        case .fist: return declineHold * timeScale
        default: return nil
        }
    }

    /// One frame. `pose` is the stabilized pose of the single visible hand, or nil with none or several.
    public mutating func update(pose: Pose?, at time: Double) -> ConfirmAnswer? {
        guard isWaiting else { return nil }
        needsRelease = pose.map { held in needsRelease.filter { $0 == held } } ?? []
        guard let pose, required(for: pose) != nil, !needsRelease.contains(pose) else {
            if let current = run, time - current.lastSeen > gap { run = nil }
            return nil
        }
        if let current = run, current.pose == pose, time - current.lastSeen <= gap {
            run = (pose, current.since, time)
        } else {
            run = (pose, time, time)
        }
        guard let held = run, time - held.since >= required(for: pose)! else { return nil }
        end()
        return pose == .palm ? .confirmed : .declined
    }
}
