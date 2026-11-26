import Foundation
import Perception

/// One step of a two-hand transform: how much to zoom and turn since the last step, and the totals since it began.
public struct TransformUpdate: Equatable {
    /// Multiplicative size change since the last update (1.02 grows by 2%); 1 while zoom is still inside its dead zone.
    public var zoom: Double
    /// Turn since the last update in radians, counter-clockwise positive; 0 while rotation is inside its dead zone.
    public var rotation: Double
    public var totalZoom: Double
    public var totalRotation: Double
    /// The middle of the two hands, in the same aspect-corrected camera units as `ClapHand`.
    public var center: Point
}

public enum TransformEvent: Equatable {
    case changed(TransformUpdate)
    case ended
}

/// Both hands hold a pinch; moving them apart or together zooms and turning the line between them rotates.
///
/// Distance is measured in palm sizes, so a hand pair at 30 cm and at 80 cm give the same zoom for the same gesture.
/// The line's angle is an undirected one (the tracker may swap its two hands any frame). To begin, the pinches must be
/// held about a third of a second without the hands moving much; then each of zoom and rotation switches on
/// independently once it passes its dead zone, so a zoom that wobbles a little never rotates and the other way round.
/// It ends when either pinch has been open (or the hand lost) for a moment.
public struct TransformGesture {
    private enum Phase {
        case idle
        case settling(since: Double, gap: Double, angle: Double)
        case ready(gap: Double, angle: Double)
    }

    private var phase = Phase.idle
    private var gap = 0.0, angle = 0.0
    private var lastTime = 0.0, lastValidAt = 0.0
    private var zoomEngaged = false, rotationEngaged = false
    private var emittedGap = 0.0, emittedAngle = 0.0
    private var totalZoom = 1.0, totalRotation = 0.0
    private var emitted = false
    private var gapSeries = RecentSeries(window: 0.5), angleSeries = RecentSeries(window: 0.5)
    private let timeScale: Double
    private static let zoomDeadZone = log(1.12)
    private static let rotationDeadZone = 10.0 * Double.pi / 180
    /// A zoom or turn must also be quick when it crosses its dead zone (about 20% a second, about 15° a second); two hands that
    /// merely drift apart while holding something never zoom.
    private static let zoomRate = 0.2
    private static let rotationRate = 0.25
    private static let settleTolerance = (gap: 0.12, angle: 12.0 * Double.pi / 180)

    public init(timeScale: Double = 1) { self.timeScale = timeScale }

    /// True from the moment both hands pinch until the transform ends, so the rest of the pipeline leaves the hands alone.
    public var isEngaged: Bool { if case .idle = phase { return false } else { return true } }
    public var isZooming: Bool { zoomEngaged }
    public var isRotating: Bool { rotationEngaged }

    public mutating func reset() { self = TransformGesture(timeScale: timeScale) }

    public mutating func update(_ hands: [ClapHand], at now: Double) -> TransformEvent? {
        guard hands.count == 2, hands.allSatisfy({ $0.pose == .pinch && $0.size > 0.02 && $0.center.x.isFinite && $0.center.y.isFinite }) else {
            guard isEngaged, now - lastValidAt > 0.15 else { return nil }
            let wasEmitting = emitted
            reset()
            return wasEmitting ? .ended : nil
        }
        let (a, b) = hands[0].center.x <= hands[1].center.x ? (hands[0], hands[1]) : (hands[1], hands[0])
        let measuredGap = log(a.center.distance(to: b.center) / ((a.size + b.size) / 2))
        let rawAngle = atan2(b.center.y - a.center.y, b.center.x - a.center.x)
        let center = Point((a.center.x + b.center.x) / 2, (a.center.y + b.center.y) / 2)
        let dt = now - lastTime
        let first = !isEngaged
        lastTime = now; lastValidAt = now
        if first {
            gap = measuredGap; angle = rawAngle
        } else {
            let blend = 1 - exp(-dt / 0.05)
            var step = rawAngle - angle
            step -= (step / .pi).rounded() * .pi
            gap += (measuredGap - gap) * blend
            angle += step * blend
        }
        gapSeries.add(gap, at: now); angleSeries.add(angle, at: now)
        switch phase {
        case .idle:
            phase = .settling(since: now, gap: gap, angle: angle)
            return nil
        case .settling(let since, let referenceGap, let referenceAngle):
            if abs(gap - referenceGap) > Self.settleTolerance.gap || abs(angle - referenceAngle) > Self.settleTolerance.angle {
                phase = .settling(since: now, gap: gap, angle: angle)
            } else if now - since >= 0.3 * timeScale {
                phase = .ready(gap: gap, angle: angle)
            }
            return nil
        case .ready(let baseGap, let baseAngle):
            if !zoomEngaged, abs(gap - baseGap) > Self.zoomDeadZone, abs(gapSeries.slope(minSpan: 0.1) ?? 0) >= Self.zoomRate / timeScale.squareRoot() {
                zoomEngaged = true; emittedGap = gap
            }
            if !rotationEngaged, abs(angle - baseAngle) > Self.rotationDeadZone, abs(angleSeries.slope(minSpan: 0.1) ?? 0) >= Self.rotationRate / timeScale.squareRoot() {
                rotationEngaged = true; emittedAngle = angle
            }
            guard zoomEngaged || rotationEngaged else { return nil }
            let zoom = zoomEngaged ? exp(gap - emittedGap) : 1
            let rotation = rotationEngaged ? -(angle - emittedAngle) : 0
            guard abs(log(zoom)) > 0.002 || abs(rotation) > 0.002 else { return nil }
            if zoomEngaged { emittedGap = gap }
            if rotationEngaged { emittedAngle = angle }
            totalZoom *= zoom; totalRotation += rotation
            emitted = true
            return .changed(TransformUpdate(zoom: zoom, rotation: rotation, totalZoom: totalZoom, totalRotation: totalRotation, center: center))
        }
    }
}
