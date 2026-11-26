import Foundation

/// Sizes the HUD by the visual angle it subtends, so a ring or a line of text looks the same size on a 10-inch
/// notebook at arm's length and on a 120-inch projector across the room.
///
/// The reference is the HUD's design size on a 13-inch MacBook Air (0.195 mm per point) seen from 55 cm, where the
/// scale is 1. Elsewhere the scale is the number of points that subtend the same angle, divided by the design points.
/// It is clamped so text never drops below `minimumFontPoints`, smoothed so the HUD does not pulse as the head moves
/// (a slow exponential approach in log scale, which ignores changes under `deadband`), and it holds its value while
/// no distance is known.
public struct ViewingAngleSizing: Equatable {
    public struct Configuration: Equatable, Sendable {
        public var referenceMillimetresPerPoint: Double
        public var referenceDistanceMM: Double
        public var designFontPoints: Double
        public var minimumFontPoints: Double
        public var maximumScale: Double
        public var timeConstant: Double
        public var deadband: Double

        public init(referenceMillimetresPerPoint: Double = 0.195, referenceDistanceMM: Double = 550, designFontPoints: Double = 13,
                    minimumFontPoints: Double = 10, maximumScale: Double = 6, timeConstant: Double = 0.8, deadband: Double = 0.03) {
            self.referenceMillimetresPerPoint = referenceMillimetresPerPoint; self.referenceDistanceMM = referenceDistanceMM
            self.designFontPoints = designFontPoints; self.minimumFontPoints = minimumFontPoints; self.maximumScale = maximumScale
            self.timeConstant = timeConstant; self.deadband = deadband
        }

        public static let standard = Configuration()

        public var minimumScale: Double { minimumFontPoints / designFontPoints }
    }

    /// Points that subtend `degrees` at `distanceMM` on a display with `millimetresPerPoint`.
    public static func points(degrees: Double, distanceMM: Double, millimetresPerPoint: Double) -> Double {
        2 * distanceMM * tan(degrees * .pi / 360) / millimetresPerPoint
    }

    /// The angle in degrees that `points` subtend.
    public static func degrees(points: Double, distanceMM: Double, millimetresPerPoint: Double) -> Double {
        2 * atan(points * millimetresPerPoint / 2 / distanceMM) * 180 / .pi
    }

    public var configuration: Configuration
    public private(set) var scale: Double
    /// Whether the last target was outside the allowed range and clamped.
    public private(set) var clamped = false
    private var lastTime: Double?

    public init(configuration: Configuration = .standard) {
        self.configuration = configuration; scale = 1
    }

    /// The unsmoothed, unclamped scale for a viewing distance and display density.
    public func idealScale(distanceMM: Double, millimetresPerPoint: Double) -> Double {
        let c = configuration
        return (distanceMM / c.referenceDistanceMM) * (c.referenceMillimetresPerPoint / millimetresPerPoint)
    }

    @discardableResult
    public mutating func update(distanceMM: Double?, millimetresPerPoint: Double, at time: Double) -> Double {
        defer { lastTime = time }
        guard let distanceMM, distanceMM > 0, millimetresPerPoint > 0 else { return scale }
        let ideal = idealScale(distanceMM: distanceMM, millimetresPerPoint: millimetresPerPoint)
        let target = min(configuration.maximumScale, max(configuration.minimumScale, ideal))
        clamped = target != ideal
        guard let last = lastTime, time > last else { scale = target; return scale }
        let error = log(target / scale)
        guard abs(error) > configuration.deadband else { return scale }
        let step = 1 - exp(-(time - last) / configuration.timeConstant)
        scale *= exp(error * step)
        return scale
    }

    public mutating func reset() { lastTime = nil; scale = 1; clamped = false }
}
