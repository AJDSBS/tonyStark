import Foundation

/// What drawing a scene costs, counted the way the renderer batches it: one draw call per pipeline that has anything to draw
/// (lines, fills, glow, grid, symbols), and one for the text layer.
public struct FrameCost: Equatable, Sendable {
    public var drawCalls: Int
    public var instances: Int
    public var vertices: Int
    /// Pixels shaded divided by the display's pixels: 1 means every pixel is covered once.
    public var overdraw: Double
    /// Estimated GPU and compositing time in milliseconds on the budget's reference machine.
    public var estimatedMilliseconds: Double

    public init(drawCalls: Int, instances: Int, vertices: Int, overdraw: Double, estimatedMilliseconds: Double) {
        self.drawCalls = drawCalls; self.instances = instances; self.vertices = vertices; self.overdraw = overdraw; self.estimatedMilliseconds = estimatedMilliseconds
    }
}

/// The budget a frame must stay inside. The constants model a base MacBook Air M1 (7-core GPU) and are assumptions, not
/// measurements: they are deliberately conservative, a quarter or less of the peak rates Apple publishes, because blended
/// alpha fills and many small draws never reach peak.
public struct FrameBudget: Equatable, Sendable {
    public var frameMilliseconds: Double
    /// The hologram's share of a frame. The rest belongs to the window server, the app and the camera pipeline.
    public var hologramMilliseconds: Double
    public var maximumDrawCalls: Int
    public var maximumVertices: Int
    public var maximumOverdraw: Double
    public var vertexRate: Double
    public var blendedFillRate: Double
    public var perDrawCallMilliseconds: Double
    public var compositeMilliseconds: Double

    /// 60 fps on a base M1: 16.67 ms per frame, half of it for the hologram.
    public static let baseM1At60 = FrameBudget(
        frameMilliseconds: 1000.0 / 60, hologramMilliseconds: 8, maximumDrawCalls: 16, maximumVertices: 120_000, maximumOverdraw: 3.0,
        vertexRate: 400_000_000, blendedFillRate: 4_000_000_000, perDrawCallMilliseconds: 0.03, compositeMilliseconds: 0.6)

    public func fraction(of cost: FrameCost) -> Double {
        max(cost.estimatedMilliseconds / hologramMilliseconds, Double(cost.drawCalls) / Double(maximumDrawCalls),
            Double(cost.vertices) / Double(maximumVertices), cost.overdraw / maximumOverdraw)
    }
}

public enum FrameCostModel {
    /// Cost of `scene` on a display `size` points across drawn at `backingScale` pixels per point.
    public static func estimate(_ scene: HologramScene, displaySize size: CGSize, backingScale: Double, budget: FrameBudget = .baseM1At60) -> FrameCost {
        guard !scene.isEmpty else { return FrameCost(drawCalls: 0, instances: 0, vertices: 0, overdraw: 0, estimatedMilliseconds: 0) }
        let displayPixels = Double(size.width * size.height) * backingScale * backingScale
        let pixelsPerPoint = backingScale * backingScale
        var vertices = 0
        var shaded = 0.0

        func segments(radius: Double) -> Int { max(24, min(180, Int(radius * backingScale / 3))) }
        for ring in scene.rings {
            vertices += segments(radius: ring.radius) * 6
            shaded += 2 * Double.pi * ring.radius * ring.lineWidth * pixelsPerPoint
        }
        for arc in scene.arcs {
            let span = arc.endAngle - arc.startAngle
            let count = max(2, Int(span / (Double.pi / 45)) + 1)
            vertices += count * 6 + count * 6
            shaded += 0.5 * span * (arc.outerRadius * arc.outerRadius - arc.innerRadius * arc.innerRadius) * pixelsPerPoint
        }
        for line in scene.polylines {
            vertices += max(1, line.points.count - (line.closed ? 0 : 1)) * 6
            var length = 0.0
            for pair in zip(line.points, line.points.dropFirst()) { length += hypot(Double(pair.1.x - pair.0.x), Double(pair.1.y - pair.0.y)) }
            shaded += length * line.lineWidth * pixelsPerPoint
        }
        for quad in scene.quads {
            vertices += 6 + 4 * 6
            shaded += Double(quad.size.width * quad.size.height) * pixelsPerPoint
        }
        for glow in scene.glows {
            vertices += 6
            shaded += Double.pi * glow.radius * glow.radius * pixelsPerPoint
        }
        for grid in scene.grids {
            vertices += 6
            shaded += Double.pi * grid.radius * grid.radius * pixelsPerPoint
        }
        for symbol in scene.symbols {
            vertices += 6
            shaded += symbol.points * symbol.points * pixelsPerPoint
        }
        var glyphs = 0
        for text in scene.texts {
            glyphs += text.string.count
            shaded += Double(text.string.count) * text.fontPoints * text.fontPoints * 0.6 * pixelsPerPoint
        }
        vertices += glyphs * 6
        let batches = [!scene.rings.isEmpty || !scene.polylines.isEmpty, !scene.arcs.isEmpty || !scene.quads.isEmpty, !scene.glows.isEmpty,
                       !scene.grids.isEmpty, !scene.symbols.isEmpty, !scene.texts.isEmpty]
        let drawCalls = batches.filter { $0 }.count
        let overdraw = shaded / displayPixels
        let milliseconds = Double(vertices) / budget.vertexRate * 1000 + shaded / budget.blendedFillRate * 1000
            + Double(drawCalls) * budget.perDrawCallMilliseconds + budget.compositeMilliseconds
        return FrameCost(drawCalls: drawCalls, instances: scene.elementCount, vertices: vertices, overdraw: overdraw, estimatedMilliseconds: milliseconds)
    }
}
