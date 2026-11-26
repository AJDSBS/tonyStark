import Foundation
import Perception

/// A trackpad-style gain curve: slow movement is scaled down for precision and fast movement
/// is passed through in full for distance, with a smooth, continuous transition between.
///
/// Tony Stark points at absolute screen positions, so the gain acts on how fast the cursor
/// moves and the cursor is always drawn back toward the position the finger indicates
/// (see `AcceleratedPointer`). That keeps aiming at a target exact once the hand rests.
public struct PointerAcceleration: Equatable {
    /// Gain at and below `slowSpeed`.
    public var minGain: Double
    /// Gain at and above `fastSpeed`. Above 1 lets a fast hand travel farther than it moved.
    public var maxGain: Double
    /// Speeds in points per second at which the curve leaves and reaches its ends.
    public var slowSpeed: Double
    public var fastSpeed: Double

    public init(minGain: Double, maxGain: Double, slowSpeed: Double, fastSpeed: Double) {
        self.minGain = minGain; self.maxGain = maxGain; self.slowSpeed = slowSpeed; self.fastSpeed = fastSpeed
    }

    /// No acceleration: the pointer follows the finger one to one.
    public static let off = PointerAcceleration(minGain: 1, maxGain: 1, slowSpeed: 0, fastSpeed: 1)

    public func gain(atSpeed speed: Double) -> Double {
        guard fastSpeed > slowSpeed else { return maxGain }
        let u = min(1, max(0, (speed - slowSpeed) / (fastSpeed - slowSpeed)))
        return minGain + (maxGain - minGain) * u * u * (3 - 2 * u)
    }
}

/// Applies a `PointerAcceleration` curve to a stream of absolute positions. The output
/// advances by the gain times the input's displacement, and a leash pulls it back toward the
/// input so that at rest it lands exactly on the input position.
public struct AcceleratedPointer {
    public var curve: PointerAcceleration
    /// Time constant in seconds with which the output returns to the input.
    public var leashTime: Double
    private var output: Point?
    private var lastInput = Point(0, 0)
    private var lastTime = 0.0

    public init(curve: PointerAcceleration, leashTime: Double) { self.curve = curve; self.leashTime = leashTime }

    public mutating func reset() { output = nil }

    /// `speed` is the input's speed in points per second.
    public mutating func update(_ input: Point, speed: Double, at time: Double) -> Point {
        let dt = time - lastTime
        guard let previous = output, dt > 0, dt < 0.5 else {
            output = input; lastInput = input; lastTime = time
            return input
        }
        let gain = curve.gain(atSpeed: speed)
        var next = Point(previous.x + gain * (input.x - lastInput.x), previous.y + gain * (input.y - lastInput.y))
        let pull = 1 - exp(-dt / max(1e-3, leashTime))
        next = Point(next.x + pull * (input.x - next.x), next.y + pull * (input.y - next.y))
        output = next; lastInput = input; lastTime = time
        return next
    }
}
