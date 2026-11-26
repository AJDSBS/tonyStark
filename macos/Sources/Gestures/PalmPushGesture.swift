import Foundation
import Perception

/// A steady open palm pushed at the camera, then stopped: `dismiss`.
///
/// The palm's apparent size is the depth cue: it grows by a third or more (up to double) within about half a second, at
/// some moment quickly, while the palm stays on its spot and stays open, and then stops growing. Each of those rules removes a lookalike. Leaning in grows
/// the hand too slowly, reaching or swatting moves it sideways, handing something over or adjusting glasses are not an
/// open palm, and a hand that was never still has no spot to push from.
public struct PalmPushGesture {
    private enum Phase {
        case waiting
        case pushing(base: SteadyPalm.Base, start: Double)
    }

    private var steady: SteadyPalm
    private var phase = Phase.waiting
    private var sizes = RecentSeries(window: 0.2)
    private var peakSlope = 0.0
    private var lastPalmAt = 0.0
    private var cooldownUntil = 0.0
    private let timeScale: Double
    private static let growth = 1.3
    private static let furthest = 2.0
    private static let duration = 0.6
    private static let lateral = 0.8
    /// The size grows at least this fast (per second, as a log) at some moment of a push, and is almost still at the end.
    private static let quickest = 0.9
    private static let stoppedBelow = 0.35

    /// `quiet` is how long the hand must have shown no aiming, closing or pinching pose first.
    public init(timeScale: Double = 1, quiet: Double = 1.0) {
        self.timeScale = timeScale
        steady = SteadyPalm(hold: 0.35, quiet: quiet, timeScale: timeScale)
    }

    public var isPushing: Bool { if case .pushing = phase { return true } else { return false } }

    public mutating func reset() { steady.reset(); phase = .waiting; sizes.clear() }

    /// True once, when the push has been made and the palm has come to rest.
    public mutating func update(_ hand: ClapHand?, at now: Double) -> Bool {
        let state = steady.update(hand, at: now)
        guard now >= cooldownUntil else { phase = .waiting; return false }
        switch phase {
        case .waiting:
            guard case .departed(let base) = state, let hand, hand.pose == .palm else { return false }
            phase = .pushing(base: base, start: now)
            peakSlope = 0
            sizes.clear()
            sizes.add(log(hand.size), at: now)
            return false
        case .pushing(let base, let start):
            guard let hand, hand.pose == .palm else {
                if now - lastPalmAt > 0.15 { phase = .waiting }
                return false
            }
            lastPalmAt = now
            sizes.add(log(hand.size), at: now)
            let ratio = hand.size / base.size
            if now - start > Self.duration * timeScale || ratio < 0.9 || ratio > Self.furthest
                || hand.center.distance(to: base.center) / base.size > Self.lateral {
                phase = .waiting
                return false
            }
            guard let slope = sizes.slope(minSpan: 0.12) else { return false }
            peakSlope = max(peakSlope, slope)
            guard ratio >= Self.growth, peakSlope >= Self.quickest / timeScale, abs(slope) < Self.stoppedBelow else { return false }
            phase = .waiting
            cooldownUntil = now + 1.2
            return true
        }
    }
}
