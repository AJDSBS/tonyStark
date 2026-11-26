import Foundation
import Gestures
import Perception

/// Where a pointing hand is aiming, as a position on a display.
public struct ResolvedAim: Equatable {
    public var displayID: DisplayID
    /// 0...1 from the top-left of the display.
    public var position: Point
    /// How the position was found: "ray", "trackpad" or "fallback".
    public var mode: String

    public init(displayID: DisplayID, position: Point, mode: String) {
        self.displayID = displayID; self.position = position; self.mode = mode
    }
}

/// Aiming that does not go through a camera-to-display mapping: the spatial pointer, which follows the eye and the fingertip
/// along a ray to a calibrated screen and switches to an air trackpad when the screen is far. The engine asks it for every
/// frame of the camera it serves, then runs the answer through the same cursor smoothing, hold and rendering as any other aim.
/// When it has nothing to say (no spatial calibration yet), the engine falls back to the four-point mapping of the route.
public protocol AimResolver: AnyObject {
    /// The camera this resolver serves; frames from other cameras are never offered to it.
    var cameraID: String { get }
    /// `handIndex` is the pointing hand in `frame.hands`, or nil while no hand is pointing (the trackpad clutches).
    func resolve(frame: HandFrame, handIndex: Int?) -> ResolvedAim?
}
