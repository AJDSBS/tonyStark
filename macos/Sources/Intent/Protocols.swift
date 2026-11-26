import Foundation
import Gestures
import Perception

public typealias DisplayID = UInt32

/// A camera/display pair with the mapping from fingertip position to screen position.
public struct Route: Codable, Equatable {
    public let cameraID: String
    public let displayID: DisplayID
    public let mapping: Calibration
    public var id: String { "\(cameraID)|\(displayID)" }

    public init(cameraID: String, displayID: DisplayID, mapping: Calibration) {
        self.cameraID = cameraID; self.displayID = displayID; self.mapping = mapping
    }
}

/// The display arrangement in global desktop points.
public protocol DisplayLayout {
    var ids: [DisplayID] { get }
    func bounds(of id: DisplayID) -> CGRect?
    func displayName(_ id: DisplayID) -> String
}

extension DisplayLayout {
    /// Keeps a point on an actual screen; gaps between displays clamp to the nearest one.
    public func clamp(_ p: CGPoint) -> CGPoint {
        let displays = ids.compactMap { bounds(of: $0) }
        if displays.contains(where: { $0.contains(p) }) { return p }
        return displays.map { r in
            CGPoint(x: min(r.maxX - 1, max(r.minX, p.x)), y: min(r.maxY - 1, max(r.minY, p.y)))
        }.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) } ?? .zero
    }
}

/// Live settings the engine reads on every frame.
public protocol IntentContext: AnyObject {
    /// True only when commands may act on the computer: live control is on,
    /// permission is granted, and the user is not calibrating.
    var isLive: Bool { get }
    var isCalibrating: Bool { get }
    var selectedCameraID: String? { get }
    var pinchSensitivity: Double { get }
    var routes: [Route] { get }
    /// The wedges the radial menu shows: the built-in ones, then whatever plugins registered.
    var radialMenuItems: [RadialMenuItem] { get }
    /// What the help panel lists: one line per gesture, voice command and plugin the person can use right now.
    var helpLines: [String] { get }
}

extension IntentContext {
    public var radialMenuItems: [RadialMenuItem] { RadialMenuItem.defaults }
    public var helpLines: [String] { GestureGrammar.cheatSheet(for: .extended).split(separator: "\n").map(String.init) }
}

/// What the user sees of the engine's state: status lines and the target ring.
/// HUD implements it for the screen; replay and tests use a silent version.
public protocol IntentPresenter: AnyObject {
    func setGesture(_ text: String)
    func setStatus(_ text: String)
    func setCloseTabStatus(_ text: String)
    func hideCloseTabStatus()
    func showTarget(at point: CGPoint, message: String, live: Bool)
    func hideTarget()
    /// Stark gesture events for the holographic HUD. Defaults to doing nothing.
    func hologram(_ event: HologramEvent)
}
