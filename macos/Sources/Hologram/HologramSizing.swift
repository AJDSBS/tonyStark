import Foundation
import Spatial

/// Every dimension of the hologram, authored as a visual angle in degrees so it looks the same size on a 13-inch
/// notebook at 55 cm and on a 120-inch projector across a room. `HologramSizer` turns them into points.
public struct HologramDesign: Equatable, Sendable {
    public var radialOuter = 4.6
    public var radialInner = 1.3
    public var radialGap = 0.12
    public var radialIcon = 0.85
    public var radialLabelText = 0.34
    public var radialLabelRadius = 5.6
    public var radialRing = 4.9
    public var lineWidth = 0.045
    public var edgeWidth = 0.06
    public var glowRadius = 0.9
    public var panelWidth = 7.4
    public var panelRow = 2.3
    public var panelGap = 0.25
    public var panelPadding = 0.35
    public var panelTitleText = 0.26
    public var panelValueText = 0.42
    public var sparklineHeight = 1.0
    public var previewWidth = 11.0
    public var previewMaxHeight = 8.5
    public var previewTitleText = 0.3
    public var transformRing = 4.0
    public var transformText = 0.45
    public var toastText = 0.42
    public var toastOffset = 6.0
    public var gridSpacing = 0.9
    public var gridMargin = 2.2

    public init() {}
}

/// Converts degrees of visual angle to points with `ViewingAngleSizing`: the scale it smooths from the viewing distance and
/// the display's millimetres per point multiplies the points a degree spans in the reference setup (a 13-inch MacBook Air
/// at 55 cm, where the scale is 1). The scale itself is not held up to the minimum font size, because that would inflate
/// every ring and wedge on a distant projector or a TV seen from close by just to keep a caption legible. Text alone is held
/// to the configuration's minimum font size.
public struct HologramSizer: Equatable {
    public private(set) var viewing: ViewingAngleSizing
    public let minimumFontPoints: Double

    public init(configuration: ViewingAngleSizing.Configuration = .standard) {
        minimumFontPoints = configuration.minimumFontPoints
        var geometry = configuration
        geometry.minimumFontPoints = 1
        viewing = ViewingAngleSizing(configuration: geometry)
    }

    public var scale: Double { viewing.scale }

    @discardableResult
    public mutating func update(distanceMM: Double?, millimetresPerPoint: Double, at time: Double) -> Double {
        viewing.update(distanceMM: distanceMM, millimetresPerPoint: millimetresPerPoint, at: time)
    }

    /// Points that subtend `degrees` with the current scale.
    public func points(_ degrees: Double) -> Double {
        let c = viewing.configuration
        return ViewingAngleSizing.points(degrees: degrees, distanceMM: c.referenceDistanceMM, millimetresPerPoint: c.referenceMillimetresPerPoint) * scale
    }

    /// Like `points` for text: at least the minimum font size.
    public func fontPoints(_ degrees: Double) -> Double { max(minimumFontPoints, points(degrees)) }

    /// Whether `fontPoints` is being held up to the minimum.
    public func isTextClamped(_ degrees: Double) -> Bool { points(degrees) < minimumFontPoints }

    /// Like `points` for strokes: at least one point, so a hairline stays visible on a distant projector.
    public func strokePoints(_ degrees: Double) -> Double { max(1, points(degrees)) }
}
