import Foundation
import Perception

/// Watches for an open palm that is raised and then held still. The palm push and the Space swipe both begin from one:
/// a deliberate stroke needs a quiet start, and a hand that is moving about (waving, reaching, gesturing) never has one.
///
/// "Still" is measured against where the palm first settled, in palm sizes, so it means the same thing at any distance
/// from the camera. A hand that was aiming, clicking, closing or pinching a moment ago does not count as freshly
/// raised: those poses are other gestures' business, and a palm that merely follows them must not start a stroke.
public struct SteadyPalm {
    public struct Base: Equatable {
        public var center: Point
        public var size: Double
        public var since: Double
    }

    public enum State: Equatable {
        case idle
        case settling
        case steady(Base)
        /// The palm just moved off a steady spot; `Base` is where it was held.
        case departed(Base)
    }

    private let hold: Double
    private let quiet: Double
    private var anchor: Base?
    private var steadyBase: Base?
    private var smoothed: (center: Point, size: Double)?
    private var lastPalmAt: Double?
    private var lastCommandPoseAt = -Double.infinity
    /// How far the palm may wander from where it settled, in palm sizes, and how much its apparent size may change.
    private static let centerTolerance = 0.3
    private static let sizeTolerance = 0.06
    /// A palm that reads as something else for this long has really gone.
    private static let gap = 0.15
    /// Tracker noise would break "still" on its own, so the palm is judged on a short running average (time constant 80 ms),
    /// and the spot it settled on is that average once it has had 150 ms to converge.
    private static let averaging = 0.08
    private static let converge = 0.15

    public init(hold: Double = 0.4, quiet: Double = 1.0, timeScale: Double = 1) {
        self.hold = hold * timeScale; self.quiet = quiet * timeScale
    }

    public mutating func reset() {
        anchor = nil; steadyBase = nil; smoothed = nil; lastPalmAt = nil; lastCommandPoseAt = -.infinity
    }

    public mutating func update(_ hand: ClapHand?, at now: Double) -> State {
        if let pose = hand?.pose, pose == .point || pose == .fist || pose == .pinch || pose == .twoFingers { lastCommandPoseAt = now }
        guard let hand, hand.pose == .palm else {
            guard let last = lastPalmAt, now - last <= Self.gap else {
                anchor = nil; steadyBase = nil; smoothed = nil; lastPalmAt = nil
                return .idle
            }
            return steadyBase.map { .steady($0) } ?? .settling
        }
        var average = (center: hand.center, size: hand.size)
        if let smoothed, let last = lastPalmAt {
            let blend = 1 - exp(-(now - last) / Self.averaging)
            average = (Point(smoothed.center.x + (hand.center.x - smoothed.center.x) * blend, smoothed.center.y + (hand.center.y - smoothed.center.y) * blend),
                       smoothed.size + (hand.size - smoothed.size) * blend)
        }
        smoothed = average
        lastPalmAt = now
        guard var current = anchor else {
            anchor = Base(center: average.center, size: average.size, since: now)
            return .settling
        }
        if now - current.since < Self.converge {
            current.center = average.center; current.size = average.size
            anchor = current
        }
        let drift = average.center.distance(to: current.center) / current.size
        if drift > Self.centerTolerance || abs(log(average.size / current.size)) > Self.sizeTolerance {
            let left = steadyBase
            anchor = Base(center: average.center, size: average.size, since: now)
            steadyBase = nil
            return left.map { .departed($0) } ?? .settling
        }
        if steadyBase == nil, now - current.since >= hold, now - lastCommandPoseAt >= quiet { steadyBase = current }
        return steadyBase.map { .steady($0) } ?? .settling
    }
}
