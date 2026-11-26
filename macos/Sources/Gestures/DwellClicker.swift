import Foundation
import Perception

/// Clicking without a palm gesture, for users who cannot reliably make one: hold the pointer still and it clicks.
public struct DwellConfig: Codable, Equatable {
    /// How long the pointer must stay put.
    public var seconds: Double
    /// How far it may wander, in points on a 2560-wide display; scaled to the real display by the engine.
    public var radius: Double

    public init(seconds: Double = 1.0, radius: Double = 14) {
        self.seconds = min(3, max(0.5, seconds)); self.radius = radius
    }
}

public struct DwellClicker {
    public var config: DwellConfig
    /// 0 when the pointer has just moved, 1 at the moment of the click.
    public private(set) var progress = 0.0
    private var anchor: Point?
    private var since = 0.0
    private var fired = false

    public init(_ config: DwellConfig = DwellConfig()) { self.config = config }

    public mutating func reset() { anchor = nil; progress = 0; fired = false }

    /// Feed every cursor position (display points); `radius` is already in the same units. True when a click is due.
    public mutating func update(_ point: Point, radius: Double, at now: Double) -> Bool {
        guard let start = anchor else { anchor = point; since = now; return false }
        let distance = point.distance(to: start)
        // After a click the pointer must leave the area before it can click again, or a resting hand would click forever.
        if fired {
            if distance > 2 * radius { anchor = point; since = now; fired = false; progress = 0 }
            return false
        }
        if distance > radius { anchor = point; since = now; progress = 0; return false }
        progress = min(1, (now - since) / config.seconds)
        guard now - since >= config.seconds else { return false }
        fired = true
        return true
    }
}
