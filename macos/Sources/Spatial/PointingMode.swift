import Foundation

/// How the pointer turns the hand into a cursor position.
public enum PointingMode: String, Codable, Equatable, Sendable {
    /// Absolute: the ray from the sighting eye through the fingertip, intersected with the calibrated screens.
    case ray
    /// Relative: hand movement moves the cursor like a trackpad, for far screens and far users.
    case trackpad
    /// Absolute through the Phase 0 four-point mapping, while the face is lost.
    case fallback
}

/// Chooses between absolute ray pointing and the air trackpad by how far away the user is, with hysteresis so it
/// never flickers: it changes only when the condition has held for `persistence` seconds, at least
/// `minimumDwell` seconds after the last change, and the thresholds to enter and leave are apart.
///
/// "Far" is `farness` ≥ 1: the eye more than `farDistanceMM` from the camera (iris and hand landmarks get too
/// small to place in depth), or the screen narrower than `minimumAngularWidthDegrees` (a degree of aiming error is
/// then a large share of the screen). It returns to absolute once farness is below `exitRatio`.
public struct DistanceModeSwitch: Equatable {
    public struct Configuration: Equatable, Sendable {
        public var farDistanceMM: Double
        public var minimumAngularWidthDegrees: Double
        public var exitRatio: Double
        public var persistence: Double
        public var minimumDwell: Double

        public init(farDistanceMM: Double = 1500, minimumAngularWidthDegrees: Double = 10, exitRatio: Double = 0.8,
                    persistence: Double = 0.3, minimumDwell: Double = 1.0) {
            self.farDistanceMM = farDistanceMM; self.minimumAngularWidthDegrees = minimumAngularWidthDegrees
            self.exitRatio = exitRatio; self.persistence = persistence; self.minimumDwell = minimumDwell
        }

        public static let standard = Configuration()
    }

    public var configuration: Configuration
    public private(set) var relative: Bool
    private var candidateSince: Double?
    private var lastChange = -Double.infinity

    public init(configuration: Configuration = .standard, relative: Bool = false) {
        self.configuration = configuration; self.relative = relative
    }

    public func farness(eyeDistanceMM: Double, angularWidthDegrees: Double?) -> Double {
        let byDistance = eyeDistanceMM / configuration.farDistanceMM
        let byAngle = angularWidthDegrees.map { configuration.minimumAngularWidthDegrees / max(0.01, $0) } ?? 0
        return max(byDistance, byAngle)
    }

    /// Feeds one reading; returns whether the trackpad should be used.
    @discardableResult
    public mutating func update(farness: Double, at time: Double) -> Bool {
        let wanted = relative ? farness > configuration.exitRatio : farness >= 1
        guard wanted != relative else { candidateSince = nil; return relative }
        let since = candidateSince ?? time
        candidateSince = since
        if time - since >= configuration.persistence, time - lastChange >= configuration.minimumDwell {
            relative = wanted; lastChange = time; candidateSince = nil
        }
        return relative
    }

    public mutating func reset(relative: Bool = false) {
        self.relative = relative; candidateSince = nil; lastChange = -.infinity
    }
}

/// Keeps the cursor from jumping when the pointing model changes. At a change, the difference between where the
/// cursor is and where the new model puts it becomes an offset that is added to the new model's output and then
/// absorbed: mostly while the hand moves (a correction made during movement goes unnoticed), by at most
/// `motionShare` of each step the model takes, and slowly at rest, gliding at no more than `glideSpeed` points per
/// second. While `holding`, the offset is kept as it is; the 2D fallback uses that, because its error after a chair
/// move is a steady bias that the offset measures.
public struct Handoff: Equatable {
    public var absorbTime: Double
    /// Points of model movement that would absorb the whole offset, before the `motionShare` cap.
    public var absorbDistance: Double
    public var motionShare: Double
    public var glideSpeed: Double
    public private(set) var offset = (x: 0.0, y: 0.0)
    public private(set) var holding = false
    private var last: (x: Double, y: Double, time: Double)?

    public init(absorbTime: Double = 0.5, absorbDistance: Double = 250, motionShare: Double = 0.5, glideSpeed: Double = 300) {
        self.absorbTime = absorbTime; self.absorbDistance = absorbDistance; self.motionShare = motionShare; self.glideSpeed = glideSpeed
    }

    public static func == (a: Handoff, b: Handoff) -> Bool {
        a.offset == b.offset && a.holding == b.holding && a.absorbTime == b.absorbTime && a.absorbDistance == b.absorbDistance
    }

    public var magnitude: Double { hypot(offset.x, offset.y) }

    /// Starts a handoff from the displayed position to the new model's first output.
    public mutating func begin(displayed: (x: Double, y: Double), model: (x: Double, y: Double), holding: Bool, at time: Double) {
        offset = (displayed.x - model.x, displayed.y - model.y)
        self.holding = holding
        last = (model.x, model.y, time)
    }

    public mutating func release() { holding = false }

    public mutating func clear() { offset = (0, 0); holding = false; last = nil }

    /// The displayed position for the model's output.
    public mutating func apply(_ model: (x: Double, y: Double), at time: Double) -> (x: Double, y: Double) {
        let size = hypot(offset.x, offset.y)
        if !holding, size > 0, let previous = last, time > previous.time {
            let dt = time - previous.time
            let moved = hypot(model.x - previous.x, model.y - previous.y)
            let byMotion = min(size * (1 - exp(-moved / absorbDistance)), motionShare * moved)
            let byTime = min(size * (1 - exp(-dt / absorbTime)), glideSpeed * dt)
            let next = max(0, size - byMotion - byTime)
            offset = next < 0.05 ? (0, 0) : (offset.x * next / size, offset.y * next / size)
        }
        last = (model.x, model.y, time)
        return (model.x + offset.x, model.y + offset.y)
    }
}
