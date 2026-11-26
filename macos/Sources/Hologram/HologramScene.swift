import Foundation

/// A colour in linear-ish sRGB with premultiplication left to the renderer.
public struct HologramColor: Equatable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float
    public var alpha: Float

    public init(_ red: Float, _ green: Float, _ blue: Float, _ alpha: Float = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public func withAlpha(_ value: Float) -> HologramColor { HologramColor(red, green, blue, value) }
    public func fading(_ factor: Double) -> HologramColor { HologramColor(red, green, blue, alpha * Float(max(0, min(1, factor)))) }

    public static let cyan = HologramColor(0.25, 0.9, 1.0)
    public static let ice = HologramColor(0.78, 0.96, 1.0)
    public static let amber = HologramColor(1.0, 0.72, 0.22)
    public static let alert = HologramColor(1.0, 0.32, 0.3)
}

/// A circle outline. Every size in the scene is in global desktop points, already converted from degrees of visual angle.
public struct HologramRing: Equatable, Sendable {
    public var center: CGPoint
    public var radius: Double
    public var lineWidth: Double
    public var color: HologramColor
}

/// A filled annular sector. Angles are radians clockwise from 12 o'clock, the radial menu's convention.
public struct HologramArc: Equatable, Sendable {
    public var center: CGPoint
    public var innerRadius: Double
    public var outerRadius: Double
    public var startAngle: Double
    public var endAngle: Double
    public var fill: HologramColor
    public var edge: HologramColor
    public var edgeWidth: Double
    /// The menu wedge this sector draws, so tests and the renderer can tell wedges apart.
    public var tag: Int?
}

public struct HologramPolyline: Equatable, Sendable {
    public var points: [CGPoint]
    public var lineWidth: Double
    public var color: HologramColor
    public var closed: Bool
    /// Part of a moving card's wake, dropped first when the frame runs over budget.
    public var isTrail = false
}

/// A flat card that the renderer tilts in perspective: the mid-air window preview, a ghost of where the window was, or a panel plate.
public struct HologramQuad: Equatable, Sendable {
    public enum Style: Equatable, Sendable { case window, ghost, panel }
    public var style: Style
    public var center: CGPoint
    public var size: CGSize
    public var rotation: Double
    public var tiltX: Double
    public var tiltY: Double
    public var windowID: UInt32?
    public var fill: HologramColor
    public var edge: HologramColor
    public var edgeWidth: Double
}

public struct HologramText: Equatable, Sendable {
    public enum Anchor: Equatable, Sendable { case center, leading, trailing }
    public var string: String
    public var position: CGPoint
    public var anchor: Anchor
    public var fontPoints: Double
    public var color: HologramColor
}

public struct HologramSymbol: Equatable, Sendable {
    public var name: String
    public var center: CGPoint
    public var points: Double
    public var color: HologramColor
}

public struct HologramGlow: Equatable, Sendable {
    public var center: CGPoint
    public var radius: Double
    public var color: HologramColor
}

/// The faint grid and scanlines drawn behind a region of the hologram.
public struct HologramGrid: Equatable, Sendable {
    public var center: CGPoint
    public var radius: Double
    public var spacing: Double
    public var alpha: Double
}

/// Everything one frame draws, with no reference to Metal or SwiftUI. An empty scene means the renderer stops drawing.
public struct HologramScene: Equatable, Sendable {
    public var rings: [HologramRing] = []
    public var arcs: [HologramArc] = []
    public var polylines: [HologramPolyline] = []
    public var quads: [HologramQuad] = []
    public var texts: [HologramText] = []
    public var symbols: [HologramSymbol] = []
    public var glows: [HologramGlow] = []
    public var grids: [HologramGrid] = []

    public init() {}

    public var isEmpty: Bool {
        rings.isEmpty && arcs.isEmpty && polylines.isEmpty && quads.isEmpty && texts.isEmpty && symbols.isEmpty && glows.isEmpty && grids.isEmpty
    }

    public var elementCount: Int {
        rings.count + arcs.count + polylines.count + quads.count + texts.count + symbols.count + glows.count + grids.count
    }
}
