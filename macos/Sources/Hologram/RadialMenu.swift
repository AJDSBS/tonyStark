import Foundation
import Intent

/// The radial menu's geometry, shared with the engine: wedge `i` of `n` is centred at `i * 360 / n` degrees clockwise from
/// 12 o'clock and spans `360 / n` degrees; a dead zone at the centre highlights nothing.
public enum RadialMenuGeometry {
    public static func centreDegrees(of index: Int, count: Int) -> Double { Double(index) * 360 / Double(count) }

    public static func spanDegrees(count: Int) -> Double { 360 / Double(count) }

    /// Degrees clockwise from 12 o'clock, in 0..<360, of an offset with x to the right and y down.
    public static func angleDegrees(of offset: CGPoint) -> Double {
        var degrees = atan2(Double(offset.x), -Double(offset.y)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return degrees
    }

    public static func index(forAngleDegrees angle: Double, count: Int) -> Int {
        let span = spanDegrees(count: count)
        var shifted = (angle + span / 2).truncatingRemainder(dividingBy: 360)
        if shifted < 0 { shifted += 360 }
        return min(count - 1, Int(shifted / span))
    }

    /// The wedge an offset from the menu centre points at, or nil inside the dead zone.
    public static func index(forOffset offset: CGPoint, count: Int, deadZoneRadius: Double) -> Int? {
        guard count > 0, hypot(Double(offset.x), Double(offset.y)) > deadZoneRadius else { return nil }
        return index(forAngleDegrees: angleDegrees(of: offset), count: count)
    }
}

/// One wedge as drawn: its sector, icon and label positions.
public struct RadialWedge: Equatable {
    public var index: Int
    public var item: RadialMenuItem
    public var startAngle: Double
    public var endAngle: Double
    public var iconCenter: CGPoint
    public var labelCenter: CGPoint
}

/// The drawn layout of a radial menu at a given scale. Pure geometry; `HologramState` animates it.
public struct RadialMenuLayout: Equatable {
    public var center: CGPoint
    public var innerRadius: Double
    public var outerRadius: Double
    public var wedges: [RadialWedge]

    public init(center: CGPoint, items: [RadialMenuItem], design: HologramDesign, sizer: HologramSizer) {
        self.center = center
        innerRadius = sizer.points(design.radialInner)
        outerRadius = sizer.points(design.radialOuter)
        let count = max(1, items.count)
        let gap = sizer.points(design.radialGap) / max(1, (innerRadius + outerRadius) / 2)
        let iconRadius = (innerRadius + outerRadius) / 2
        let labelRadius = sizer.points(design.radialLabelRadius)
        wedges = items.enumerated().map { index, item in
            let centre = RadialMenuGeometry.centreDegrees(of: index, count: count) * .pi / 180
            let half = RadialMenuGeometry.spanDegrees(count: count) * .pi / 360
            func point(_ radius: Double) -> CGPoint {
                CGPoint(x: center.x + radius * sin(centre), y: center.y - radius * cos(centre))
            }
            return RadialWedge(index: index, item: item, startAngle: centre - half + gap / 2, endAngle: centre + half - gap / 2,
                               iconCenter: point(iconRadius), labelCenter: point(labelRadius))
        }
    }

    /// The wedge whose drawn sector contains `point`, by the sector's own angles and radii; nil in the dead zone, outside
    /// the menu and in the gaps between wedges.
    public func wedge(containing point: CGPoint) -> Int? {
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        let radius = hypot(dx, dy)
        guard radius >= innerRadius, radius <= outerRadius else { return nil }
        let angle = atan2(dx, -dy)
        return wedges.first { wedge in
            var delta = angle - (wedge.startAngle + wedge.endAngle) / 2
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            return abs(delta) <= (wedge.endAngle - wedge.startAngle) / 2
        }?.index
    }
}
