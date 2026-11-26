import Foundation

/// A scene as triangles, ready to copy into a GPU buffer. Each vertex is 12 floats, laid out as the shader's `Vertex`:
/// position (x, y in points from the window's top-left), uv, premultiplication-free RGBA, and four parameters whose first is
/// the fill mode (0 solid, 1 scanline plate, 2 radial glow, 3 grid).
public struct SceneGeometry: Equatable {
    public static let floatsPerVertex = 12

    public enum Mode: Float { case solid = 0, plate = 1, glow = 2, grid = 3 }

    public var vertices: [Float] = []
    /// Window thumbnails, one quad each, keyed by window id. Drawn with the thumbnail's texture when the renderer has one.
    public var textured: [UInt32: [Float]] = [:]

    public var vertexCount: Int { vertices.count / Self.floatsPerVertex + textured.values.reduce(0) { $0 + $1.count / Self.floatsPerVertex } }

    mutating func vertex(_ x: Double, _ y: Double, _ color: HologramColor, mode: Mode = .solid, uv: (Float, Float) = (0, 0), p1: Float = 0, p2: Float = 0, p3: Float = 0) {
        vertices += [Float(x), Float(y), uv.0, uv.1, color.red, color.green, color.blue, color.alpha, mode.rawValue, p1, p2, p3]
    }
}

/// Turns a `HologramScene` into triangles. Pure geometry with no GPU types, so the renderer is a thin layer over tested logic and
/// the frame-cost model can count what is actually drawn. Text and symbols are drawn by SwiftUI, not here.
public enum SceneTessellator {
    public static let arcStep = Double.pi / 45
    public static let dash = 9.0
    public static let gap = 6.0

    public static func segments(radius: Double, backingScale: Double) -> Int { max(24, min(180, Int(radius * backingScale / 3))) }

    /// `origin` is the top-left corner of the window being drawn, in the scene's global points.
    public static func build(_ scene: HologramScene, origin: CGPoint = .zero, backingScale: Double = 2) -> SceneGeometry {
        var geometry = SceneGeometry()
        let ox = Double(origin.x), oy = Double(origin.y)
        func local(_ p: CGPoint) -> (Double, Double) { (Double(p.x) - ox, Double(p.y) - oy) }

        func line(_ a: (Double, Double), _ b: (Double, Double), width: Double, color: HologramColor) {
            let dx = b.0 - a.0, dy = b.1 - a.1, length = hypot(dx, dy)
            guard length > 1e-9 else { return }
            let nx = -dy / length * width / 2, ny = dx / length * width / 2
            geometry.vertex(a.0 + nx, a.1 + ny, color); geometry.vertex(a.0 - nx, a.1 - ny, color); geometry.vertex(b.0 + nx, b.1 + ny, color)
            geometry.vertex(b.0 + nx, b.1 + ny, color); geometry.vertex(a.0 - nx, a.1 - ny, color); geometry.vertex(b.0 - nx, b.1 - ny, color)
        }
        func triangleFan(_ points: [(Double, Double)], color: HologramColor, mode: SceneGeometry.Mode = .solid) {
            for i in 1..<points.count - 1 {
                for p in [points[0], points[i], points[i + 1]] { geometry.vertex(p.0, p.1, color, mode: mode) }
            }
        }

        for glow in scene.glows {
            let c = local(glow.center), r = glow.radius
            let corners: [(Double, Double, Float, Float)] = [(-1, -1, -1, -1), (1, -1, 1, -1), (1, 1, 1, 1), (-1, -1, -1, -1), (1, 1, 1, 1), (-1, 1, -1, 1)]
            for corner in corners { geometry.vertex(c.0 + corner.0 * r, c.1 + corner.1 * r, glow.color, mode: .glow, uv: (corner.2, corner.3)) }
        }
        for grid in scene.grids {
            let c = local(grid.center), r = grid.radius
            let color = HologramColor.cyan.fading(grid.alpha)
            let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
            for corner in corners {
                geometry.vertex(c.0 + corner.0 * r, c.1 + corner.1 * r, color, mode: .grid, uv: (Float(corner.0 * r), Float(corner.1 * r)), p1: Float(grid.spacing), p2: Float(r))
            }
        }
        for arc in scene.arcs {
            let count = max(2, Int((arc.endAngle - arc.startAngle) / arcStep) + 1)
            let c = local(arc.center)
            func point(_ radius: Double, _ angle: Double) -> (Double, Double) { (c.0 + radius * sin(angle), c.1 - radius * cos(angle)) }
            var innerEdge: [(Double, Double)] = [], outerEdge: [(Double, Double)] = []
            for i in 0...count {
                let angle = arc.startAngle + (arc.endAngle - arc.startAngle) * Double(i) / Double(count)
                innerEdge.append(point(arc.innerRadius, angle)); outerEdge.append(point(arc.outerRadius, angle))
            }
            for i in 0..<count {
                triangleFan([innerEdge[i], outerEdge[i], outerEdge[i + 1], innerEdge[i + 1]], color: arc.fill)
                line(innerEdge[i], innerEdge[i + 1], width: arc.edgeWidth, color: arc.edge)
                line(outerEdge[i], outerEdge[i + 1], width: arc.edgeWidth, color: arc.edge)
            }
            line(innerEdge[0], outerEdge[0], width: arc.edgeWidth, color: arc.edge)
            line(innerEdge[count], outerEdge[count], width: arc.edgeWidth, color: arc.edge)
        }
        for ring in scene.rings {
            let c = local(ring.center), n = segments(radius: ring.radius, backingScale: backingScale)
            for i in 0..<n {
                let a0 = 2 * Double.pi * Double(i) / Double(n), a1 = 2 * Double.pi * Double(i + 1) / Double(n)
                line((c.0 + ring.radius * sin(a0), c.1 - ring.radius * cos(a0)), (c.0 + ring.radius * sin(a1), c.1 - ring.radius * cos(a1)), width: ring.lineWidth, color: ring.color)
            }
        }
        for polyline in scene.polylines {
            let points = polyline.points.map(local)
            for (a, b) in zip(points, points.dropFirst()) { line(a, b, width: polyline.lineWidth, color: polyline.color) }
            if polyline.closed, let first = points.first, let last = points.last, points.count > 2 { line(last, first, width: polyline.lineWidth, color: polyline.color) }
        }
        for quad in scene.quads {
            let c = local(quad.center)
            let hw = Double(quad.size.width) / 2, hh = Double(quad.size.height) / 2
            let cosZ = cos(quad.rotation), sinZ = sin(quad.rotation)
            func corner(_ x: Double, _ y: Double) -> (Double, Double) {
                let rx = x * cosZ - y * sinZ, ry = x * sinZ + y * cosZ
                let depth = 1 - 0.0006 * (rx * sin(quad.tiltY) - ry * sin(quad.tiltX))
                return (c.0 + rx * cos(quad.tiltY) / max(0.4, depth), c.1 + ry * cos(quad.tiltX) / max(0.4, depth))
            }
            let corners = [corner(-hw, -hh), corner(hw, -hh), corner(hw, hh), corner(-hw, hh)]
            if quad.style != .ghost {
                for index in [0, 1, 2, 0, 2, 3] { geometry.vertex(corners[index].0, corners[index].1, quad.fill, mode: .plate) }
            }
            if quad.style == .window, let id = quad.windowID {
                let uvs: [(Float, Float)] = [(0, 0), (1, 0), (1, 1), (0, 1)]
                var floats = SceneGeometry()
                for index in [0, 1, 2, 0, 2, 3] {
                    floats.vertex(corners[index].0, corners[index].1, HologramColor(1, 1, 1, quad.edge.alpha), uv: uvs[index])
                }
                geometry.textured[id] = floats.vertices
            }
            for index in 0..<4 {
                let a = corners[index], b = corners[(index + 1) % 4]
                if quad.style == .ghost {
                    let length = hypot(b.0 - a.0, b.1 - a.1)
                    var travelled = 0.0
                    while travelled < length {
                        let end = min(length, travelled + dash)
                        line((a.0 + (b.0 - a.0) * travelled / length, a.1 + (b.1 - a.1) * travelled / length),
                             (a.0 + (b.0 - a.0) * end / length, a.1 + (b.1 - a.1) * end / length), width: quad.edgeWidth, color: quad.edge)
                        travelled += dash + gap
                    }
                } else {
                    line(a, b, width: quad.edgeWidth, color: quad.edge)
                }
            }
        }
        return geometry
    }
}
