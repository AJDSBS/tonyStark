import Foundation
import Perception

/// Casiez, Roussel and Vogel's One Euro filter: a low-pass filter whose cutoff rises with
/// the signal's speed, so a still hand is smoothed hard (no jitter) and a moving hand is
/// barely smoothed (no lag). Units are whatever the input uses, per second.
public struct OneEuroParameters: Equatable {
    /// Cutoff in Hz when the hand is still. Lower removes more jitter and adds more lag.
    public var minCutoff: Double
    /// How much the cutoff rises per unit of speed. Higher removes lag on fast moves.
    public var beta: Double
    /// Cutoff in Hz of the filter that estimates speed.
    public var derivativeCutoff: Double
    /// Speed below which beta has no effect. Tracker noise looks like slow movement, and without this floor
    /// it raises the cutoff and lets the jitter through. Zero is the original filter.
    public var deadSpeed: Double

    public init(minCutoff: Double, beta: Double, derivativeCutoff: Double, deadSpeed: Double = 0) {
        self.minCutoff = minCutoff; self.beta = beta; self.derivativeCutoff = derivativeCutoff; self.deadSpeed = deadSpeed
    }
}

/// A two-axis One Euro filter. Both axes share one cutoff, set by the speed of the whole
/// motion, so a diagonal move is smoothed the same way as a horizontal one.
public struct OneEuroFilter2D {
    public var parameters: OneEuroParameters
    private var position: Point?
    private var lastInput = Point(0, 0)
    private var lastTime = 0.0
    /// Smoothed velocity in input units per second.
    public private(set) var velocity = Point(0, 0)
    /// The cutoff in Hz used for the latest sample.
    public private(set) var cutoff: Double

    public init(_ parameters: OneEuroParameters) {
        self.parameters = parameters
        cutoff = parameters.minCutoff
    }

    public mutating func reset() {
        position = nil; velocity = Point(0, 0); cutoff = parameters.minCutoff
    }

    private static func alpha(_ dt: Double, cutoff: Double) -> Double {
        1 / (1 + 1 / (2 * .pi * max(1e-6, cutoff)) / dt)
    }

    public mutating func update(_ input: Point, at time: Double) -> Point {
        let dt = time - lastTime
        guard let previous = position, dt > 0, dt < 0.5 else {
            position = input; lastInput = input; lastTime = time; velocity = Point(0, 0); cutoff = parameters.minCutoff
            return input
        }
        let raw = Point((input.x - lastInput.x) / dt, (input.y - lastInput.y) / dt)
        let ad = Self.alpha(dt, cutoff: parameters.derivativeCutoff)
        velocity = Point(velocity.x + ad * (raw.x - velocity.x), velocity.y + ad * (raw.y - velocity.y))
        cutoff = parameters.minCutoff + parameters.beta * max(0, hypot(velocity.x, velocity.y) - parameters.deadSpeed)
        let a = Self.alpha(dt, cutoff: cutoff)
        let filtered = Point(previous.x + a * (input.x - previous.x), previous.y + a * (input.y - previous.y))
        position = filtered; lastInput = input; lastTime = time
        return filtered
    }
}
