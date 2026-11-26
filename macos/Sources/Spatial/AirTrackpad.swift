import Foundation
import Gestures
import Perception

/// Relative pointing for far screens: the fingertip's sideways and vertical movement, in millimetres, moves the cursor
/// like a finger on a trackpad. It reuses the Phase 1 cursor pieces: a One Euro filter on the hand position, and the
/// `PointerAcceleration` gain curve on its speed, so slow movement is precise and fast movement covers distance.
///
/// Clutching: whenever the hand stops pointing or is lost, the cursor stays where it is, and the next pointing hand
/// is a new anchor, so the user can lower the hand, move it back to a comfortable place and carry on (re-centering).
public struct AirTrackpad {
    public struct Configuration: Equatable {
        public var filter: OneEuroParameters
        public var acceleration: PointerAcceleration
        /// Cursor points per millimetre of hand movement at a gain of 1.
        public var pointsPerMM: Double

        public init(filter: OneEuroParameters, acceleration: PointerAcceleration, pointsPerMM: Double) {
            self.filter = filter; self.acceleration = acceleration; self.pointsPerMM = pointsPerMM
        }

        /// About 30 cm of brisk hand travel crosses a 1920-point screen; slow movement runs at under half that gain.
        public static let standard = Configuration(
            filter: OneEuroParameters(minCutoff: 1.2, beta: 0.02, derivativeCutoff: 1, deadSpeed: 8),
            acceleration: PointerAcceleration(minGain: 0.45, maxGain: 1.4, slowSpeed: 40, fastSpeed: 400),
            pointsPerMM: 5)
    }

    public var configuration: Configuration
    private var filter: OneEuroFilter2D
    private var lastHand: Point?
    public private(set) var cursor: (x: Double, y: Double)

    public init(configuration: Configuration = .standard, cursor: (x: Double, y: Double) = (0, 0)) {
        self.configuration = configuration; self.cursor = cursor
        filter = OneEuroFilter2D(configuration.filter)
    }

    /// Starts from `cursor` with a fresh anchor.
    public mutating func engage(at cursor: (x: Double, y: Double)) {
        self.cursor = cursor; clutch()
    }

    /// Lets go of the anchor; the cursor stays.
    public mutating func clutch() { filter.reset(); lastHand = nil }

    /// `hand` is the hand's position in millimetres across the camera's view, x to the user's right and y down, or
    /// nil while clutched. The cursor stays inside `screens`.
    public mutating func update(hand: Point?, at time: Double, screens: [DesktopRect]) -> (x: Double, y: Double) {
        guard let hand else { clutch(); return cursor }
        filter.parameters = configuration.filter
        let filtered = filter.update(hand, at: time)
        defer { lastHand = filtered }
        guard let previous = lastHand else { return cursor }
        let speed = hypot(filter.velocity.x, filter.velocity.y)
        let gain = configuration.acceleration.gain(atSpeed: speed) * configuration.pointsPerMM
        cursor = Self.clamp((cursor.x + (filtered.x - previous.x) * gain, cursor.y + (filtered.y - previous.y) * gain), to: screens)
        return cursor
    }

    /// The nearest point on any of `screens`.
    public static func clamp(_ p: (x: Double, y: Double), to screens: [DesktopRect]) -> (x: Double, y: Double) {
        guard !screens.isEmpty else { return p }
        if screens.contains(where: { $0.contains(x: p.x, y: p.y) }) { return p }
        return screens.map { r in (x: min(r.maxX - 1, max(r.x, p.x)), y: min(r.maxY - 1, max(r.y, p.y))) }
            .min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }!
    }
}
