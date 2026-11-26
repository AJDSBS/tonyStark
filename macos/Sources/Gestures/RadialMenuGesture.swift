import Foundation
import Perception

/// The radial menu's geometry, shared with the renderer: wedge `i` of `n` is centred at `i * 360 / n` degrees clockwise
/// from 12 o'clock and spans `360 / n` degrees, and a dead zone at the centre highlights nothing.
public enum RadialGeometry {
    /// The wedge an angle falls in. `degrees` is clockwise from 12 o'clock.
    public static func wedge(atDegrees degrees: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let width = 360.0 / Double(count)
        var normalized = degrees.truncatingRemainder(dividingBy: 360)
        if normalized < 0 { normalized += 360 }
        return Int(((normalized + width / 2) / width).rounded(.down)) % count
    }

    /// Clockwise degrees from 12 o'clock of an offset in screen orientation (x right, y down).
    public static func degrees(dx: Double, dy: Double) -> Double {
        var value = atan2(dx, -dy) * 180 / .pi
        if value < 0 { value += 360 }
        return value
    }
}

public enum RadialEvent: Equatable {
    case opened
    /// The wedge the hand points at, or nil in the dead zone.
    case highlighted(Int?)
    case confirmed(Int)
    case closed
}

/// Hold an open palm after aiming and a ring of commands opens at the cursor. Move the hand from where it opened to
/// point at a wedge, make a fist to choose it, push the palm at the camera (or lose the hand, or wait) to close it.
///
/// While it is open the engine gives this recognizer the hand and nothing else sees it. The chosen wedge is the one
/// highlighted when the hand stopped being an open palm, because closing a hand moves it a little.
public struct RadialMenuGesture {
    private enum Phase {
        case closed
        case summoning(since: Double, anchor: Point, afterAim: Bool)
        case open(Open)
    }

    private struct Open {
        var origin: Point
        var openedAt: Double
        var lastSeenAt: Double
        var highlighted: Int?
        var fistSince: Double?
        var count: Int
    }

    private var phase = Phase.closed
    private var push: PalmPushGesture
    private var lastPalmAt = 0.0
    private var lastAimAt = -Double.infinity
    private let timeScale: Double
    /// Offsets are in palm sizes: the dead zone is about 4 cm for an adult hand (and never more than 6% of the picture's height,
    /// so a hand close to the camera can still reach every wedge), and the wedge switches with 6° of hysteresis.
    private static let deadZone = 0.4
    private static let deadZoneLimit = 0.06
    private static let hysteresis = 6.0
    private static let timeout = 8.0

    public init(timeScale: Double = 1) {
        self.timeScale = timeScale
        push = PalmPushGesture(timeScale: timeScale, quiet: 0)
    }

    public var isOpen: Bool { if case .open = phase { return true } else { return false } }

    public mutating func reset() { phase = .closed; push.reset() }

    /// `aiming` says the hand is pointing and the cursor is armed. The menu opens only for a palm that was raised from aiming (within
    /// the click window, so the click has already happened), never for one raised from rest.
    public mutating func update(_ hand: ClapHand?, aiming: Bool, itemCount: Int, at now: Double) -> [RadialEvent] {
        if aiming { lastAimAt = now }
        switch phase {
        case .closed:
            guard let hand, hand.pose == .palm else {
                if now - lastPalmAt > 0.15 { phase = .closed }
                return []
            }
            lastPalmAt = now
            phase = .summoning(since: now, anchor: hand.center, afterAim: now - lastAimAt <= 0.8)
            return []
        case .summoning(let since, let anchor, let afterAim):
            guard let hand else {
                if now - lastPalmAt > 0.15 { phase = .closed }
                return []
            }
            guard hand.pose == .palm else {
                if now - lastPalmAt > 0.15 { phase = .closed }
                return []
            }
            lastPalmAt = now
            if hand.center.distance(to: anchor) / hand.size > 0.5 {
                phase = .summoning(since: now, anchor: hand.center, afterAim: afterAim)
                return []
            }
            guard afterAim, itemCount > 0, now - since >= 0.9 * timeScale else { return [] }
            phase = .open(Open(origin: hand.center, openedAt: now, lastSeenAt: now, highlighted: nil, fistSince: nil, count: itemCount))
            push.reset()
            return [.opened, .highlighted(nil)]
        case .open(var open):
            guard let hand else { return expire(at: now) }
            open.lastSeenAt = now
            if push.update(hand, at: now) { phase = .closed; return [.closed] }
            if now - open.openedAt > Self.timeout * timeScale { phase = .closed; return [.closed] }
            var events: [RadialEvent] = []
            switch hand.pose {
            case .palm:
                open.fistSince = nil
                let highlighted = Self.highlight(offset: hand.center, from: open.origin, size: hand.size, count: open.count, previous: open.highlighted)
                if highlighted != open.highlighted { open.highlighted = highlighted; events.append(.highlighted(highlighted)) }
            case .fist:
                open.fistSince = open.fistSince ?? now
                if now - open.fistSince! >= 0.15 * timeScale, let chosen = open.highlighted {
                    phase = .closed
                    return [.confirmed(chosen), .closed]
                }
            default:
                open.fistSince = nil
            }
            phase = .open(open)
            return events
        }
    }

    /// Closes the menu when the hand has been gone for half a second or it has been open too long. Call on a timer.
    public mutating func expire(at now: Double) -> [RadialEvent] {
        guard case .open(let open) = phase, now - open.lastSeenAt > 0.5 * timeScale || now - open.openedAt > Self.timeout * timeScale else { return [] }
        phase = .closed
        return [.closed]
    }

    private static func highlight(offset: Point, from origin: Point, size: Double, count: Int, previous: Int?) -> Int? {
        let dx = (offset.x - origin.x) / size, dy = (offset.y - origin.y) / size
        let radius = hypot(dx, dy)
        guard radius > min(deadZone, deadZoneLimit / size) * (previous == nil ? 1 : 0.8) else { return nil }
        let degrees = RadialGeometry.degrees(dx: dx, dy: dy)
        let raw = RadialGeometry.wedge(atDegrees: degrees, count: count)
        guard let previous, previous < count, raw != previous else { return raw }
        let width = 360.0 / Double(count)
        var away = abs(degrees - Double(previous) * width).truncatingRemainder(dividingBy: 360)
        if away > 180 { away = 360 - away }
        return away > width / 2 + hysteresis ? raw : previous
    }
}
