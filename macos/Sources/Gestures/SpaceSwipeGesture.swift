import Foundation
import Perception

public enum SwipeDirection: String, Equatable, Sendable { case left, right }

/// A flat open palm held still, then swept sideways in one stroke that stops: switch Space.
///
/// A wave reverses before it stops and is never still beforehand, so it never arms. The stroke has to be long (about
/// two palm lengths), quick, nearly level and over within about half a second; and after one swipe fires the hand
/// must be still again before another can, so the return stroke does not undo it.
public struct SpaceSwipeGesture {
    private enum Phase {
        case waiting
        case stroking(base: SteadyPalm.Base, start: Double)
    }

    private var steady: SteadyPalm
    private var phase = Phase.waiting
    private var positions = RecentSeries(window: 0.15)
    private var reachedAt: Double?
    private var farthest = 0.0
    private var lastPalmAt = 0.0
    private var cooldownUntil = 0.0
    private let timeScale: Double
    private static let length = 1.8
    private static let duration = 0.6
    private static let minimumSpeed = 3.0
    private static let level = 0.6
    private static let stoppedBelow = 1.5
    /// A hand that has really stopped has moved less than this (palm lengths) over the last 0.15 s; one that has just
    /// reversed, as a wave or a swat does, has moved far even though its average speed there is zero.
    private static let settledWithin = 0.4

    public init(timeScale: Double = 1) {
        self.timeScale = timeScale
        steady = SteadyPalm(hold: 0.45, quiet: 1.0, timeScale: timeScale)
    }

    public var isStroking: Bool { if case .stroking = phase { return true } else { return false } }

    public mutating func reset() { steady.reset(); phase = .waiting; positions.clear() }

    /// The direction of the swipe once it has been made and the hand has stopped. Sweeping right is `.right`.
    public mutating func update(_ hand: ClapHand?, at now: Double) -> SwipeDirection? {
        let state = steady.update(hand, at: now)
        guard now >= cooldownUntil else { phase = .waiting; return nil }
        switch phase {
        case .waiting:
            guard case .departed(let base) = state, let hand, hand.pose == .palm else { return nil }
            phase = .stroking(base: base, start: now)
            positions.clear(); reachedAt = nil; farthest = 0; lastPalmAt = now
            positions.add((hand.center.x - base.center.x) / base.size, at: now)
            return nil
        case .stroking(let base, let start):
            guard let hand, hand.pose == .palm else {
                if now - lastPalmAt > 0.15 { phase = .waiting }
                return nil
            }
            lastPalmAt = now
            let dx = (hand.center.x - base.center.x) / base.size, dy = (hand.center.y - base.center.y) / base.size
            positions.add(dx, at: now)
            if now - start > Self.duration * timeScale || abs(log(hand.size / base.size)) > 0.18
                || abs(dy) > Self.level * max(abs(dx), Self.length) {
                phase = .waiting
                return nil
            }
            farthest = max(farthest, abs(dx))
            // Turning back before stopping is a wave or the return stroke, not a swipe.
            if abs(dx) < farthest - 0.8 { phase = .waiting; return nil }
            if reachedAt == nil, abs(dx) >= Self.length { reachedAt = now }
            guard let reachedAt, Self.length / max(0.05, reachedAt - start) >= Self.minimumSpeed / timeScale,
                  let slope = positions.slope(minSpan: 0.08), abs(slope) < Self.stoppedBelow,
                  let spread = positions.spread(minSpan: 0.08), spread < Self.settledWithin else { return nil }
            phase = .waiting
            cooldownUntil = now + 1.0
            return dx > 0 ? .right : .left
        }
    }
}
