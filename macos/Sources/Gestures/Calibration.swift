import Foundation
import Perception

/// A four-point projective mapping from camera image coordinates to normalized
/// desktop coordinates. This is calibrated 2D aiming, not measured camera depth.
public struct Calibration: Codable, Equatable {
    private let h: [Double]
    /// A smooth correction for the bend a sweeping arm puts in the mapping, fitted when there are enough captures to see it.
    private let warp: CalibrationWarp?

    public init?(camera: [Point], desktop: [Point]) {
        guard camera.count == 4, desktop.count == 4,
              camera.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              desktop.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        // Reject folded/very small quadrilaterals. Order: TL, TR, BR, BL.
        func convexArea(_ points: [Point]) -> Bool {
            var signs: [Double] = []
            var area = 0.0
            for i in 0..<4 {
                let a = points[i], b = points[(i + 1) % 4], c = points[(i + 2) % 4]
                signs.append((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x))
                area += a.x * b.y - b.x * a.y
            }
            return abs(area) > 0.012 && (signs.allSatisfy { $0 > 0.0001 } || signs.allSatisfy { $0 < -0.0001 })
        }
        guard convexArea(camera), convexArea(desktop) else { return nil }
        var rows: [[Double]] = []
        for (p, q) in zip(camera, desktop) {
            rows.append([p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y, q.x])
            rows.append([0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y, q.y])
        }
        for col in 0..<8 {
            let pivot = (col..<8).max { abs(rows[$0][col]) < abs(rows[$1][col]) }!
            guard abs(rows[pivot][col]) > 1e-8 else { return nil }
            rows.swapAt(col, pivot)
            let divisor = rows[col][col]
            for j in col...8 { rows[col][j] /= divisor }
            for i in 0..<8 where i != col {
                let factor = rows[i][col]
                for j in col...8 { rows[i][j] -= factor * rows[col][j] }
            }
        }
        h = rows.map { $0[8] }
        warp = nil
        // A vanishing line inside the working area would make the cursor jump.
        let denominators = camera.map { h[6] * $0.x + h[7] * $0.y + 1 }
        guard denominators.allSatisfy({ $0 > 0.05 }) || denominators.allSatisfy({ $0 < -0.05 }) else { return nil }
    }

    /// Least-squares fit through any number of captures, four or more. With exactly four the fit is exact and the
    /// residuals are zero; with more, the residuals show which captures disagree with the rest.
    public static func fit(camera: [Point], desktop: [Point]) -> CalibrationFit? {
        let n = camera.count
        guard n >= 4, desktop.count == n,
              camera.allSatisfy({ $0.x.isFinite && $0.y.isFinite }), desktop.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        if n == 4 {
            guard let exact = Calibration(camera: camera, desktop: desktop) else { return nil }
            return CalibrationFit(calibration: exact, residuals: [0, 0, 0, 0])
        }
        // The captures must cover an area; a row of points cannot fix a two-dimensional mapping.
        let spreadX = (camera.map(\.x).max() ?? 0) - (camera.map(\.x).min() ?? 0)
        let spreadY = (camera.map(\.y).max() ?? 0) - (camera.map(\.y).min() ?? 0)
        guard spreadX > 0.05, spreadY > 0.05 else { return nil }
        // Normal equations AᵀA h = Aᵀb for the eight homography parameters.
        var ata = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for (p, q) in zip(camera, desktop) {
            let rows: [([Double], Double)] = [([p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y], q.x),
                                              ([0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y], q.y)]
            for (a, b) in rows {
                for i in 0..<8 {
                    for j in 0..<8 { ata[i][j] += a[i] * a[j] }
                    ata[i][8] += a[i] * b
                }
            }
        }
        for col in 0..<8 {
            let pivot = (col..<8).max { abs(ata[$0][col]) < abs(ata[$1][col]) }!
            guard abs(ata[pivot][col]) > 1e-10 else { return nil }
            ata.swapAt(col, pivot)
            let divisor = ata[col][col]
            for j in col...8 { ata[col][j] /= divisor }
            for i in 0..<8 where i != col {
                let factor = ata[i][col]
                for j in col...8 { ata[i][j] -= factor * ata[col][j] }
            }
        }
        guard let flat = Calibration(parameters: ata.map { $0[8] }, camera: camera) else { return nil }
        // A hand sweeping an arc is not a projective mapping. With five or more captures, whatever the projective
        // part leaves over is fitted as a smooth warp, and each capture is checked by predicting it from the others.
        guard n >= 5 else {
            return CalibrationFit(calibration: flat, residuals: zip(camera, desktop).map { p, q in flat.map(p).map { $0.distance(to: q) } ?? .infinity })
        }
        func warped(_ cams: [Point], _ dests: [Point], _ base: Calibration) -> Calibration? {
            let leftovers = zip(cams, dests).map { p, q -> Point in
                let m = base.map(p) ?? q
                return Point(q.x - m.x, q.y - m.y)
            }
            guard let w = CalibrationWarp.fit(camera: cams, offsets: leftovers) else { return nil }
            return Calibration(h: base.h, warp: w)
        }
        guard let fitted = warped(camera, desktop, flat) else { return nil }
        let residuals = zip(camera, desktop).map { p, q in fitted.map(p).map { $0.distance(to: q) } ?? .infinity }
        var predicted: [Double] = []
        for i in 0..<n {
            let cams = camera.enumerated().filter { $0.offset != i }.map(\.element)
            let dests = desktop.enumerated().filter { $0.offset != i }.map(\.element)
            // Without this capture the others may no longer make a mapping (five captures leave four that can fold); then
            // there is nothing to compare against.
            guard let without = Calibration.fit(camera: cams, desktop: dests)?.calibration, let guess = without.map(camera[i]) else {
                predicted.append(0); continue
            }
            predicted.append(guess.distance(to: desktop[i]))
        }
        return CalibrationFit(calibration: fitted, residuals: residuals, predictionErrors: predicted)
    }

    private init(h: [Double], warp: CalibrationWarp?) { self.h = h; self.warp = warp }

    private init?(parameters: [Double], camera: [Point]) {
        guard parameters.count == 8, parameters.allSatisfy({ $0.isFinite }) else { return nil }
        h = parameters; warp = nil
        let denominators = camera.map { h[6] * $0.x + h[7] * $0.y + 1 }
        guard denominators.allSatisfy({ $0 > 0.05 }) || denominators.allSatisfy({ $0 < -0.05 }) else { return nil }
    }

    /// Display fractions moved per unit of camera movement near the middle of the aiming area, horizontally and
    /// vertically. A large number means a small hand movement sweeps a large part of the screen, so tracker
    /// noise is magnified by the same factor.
    public func gain(around center: Point) -> Double {
        let d = 0.02
        guard let right = map(Point(center.x + d, center.y)), let left = map(Point(center.x - d, center.y)),
              let down = map(Point(center.x, center.y + d)), let up = map(Point(center.x, center.y - d)) else { return 1 }
        return (right.distance(to: left) + down.distance(to: up)) / (4 * d)
    }

    public func map(_ p: Point) -> Point? {
        guard h.count == 8 else { return nil }
        let d = h[6] * p.x + h[7] * p.y + 1
        guard abs(d) > 0.05 else { return nil }
        let x = (h[0] * p.x + h[1] * p.y + h[2]) / d
        let y = (h[3] * p.x + h[4] * p.y + h[5]) / d
        guard x.isFinite, y.isFinite else { return nil }
        guard let warp else { return Point(x, y) }
        let offset = warp.offset(at: p)
        return Point(x + offset.x, y + offset.y)
    }
}

public struct CursorFilter {
    private var previous: Point?
    private var previousTime = 0.0
    public init() {}
    public mutating func reset() { previous = nil }
    public mutating func update(_ point: Point, at time: Double) -> Point {
        guard let old = previous else { previous = point; previousTime = time; return point }
        let dt = min(0.1, max(0.001, time - previousTime))
        let alpha = 1 - exp(-dt / 0.065)
        let filtered = Point(old.x + alpha * (point.x - old.x), old.y + alpha * (point.y - old.y))
        previous = filtered; previousTime = time
        return filtered
    }
}

public struct CalibrationFit {
    public let calibration: Calibration
    /// Distance of each capture from where the fitted mapping puts it, in display fractions.
    public let residuals: [Double]
    /// How far off each capture would have been if the mapping had been fitted without it, when there are enough
    /// captures to do that. A capture that the others disagree with is the one to repeat.
    public let predictionErrors: [Double]?
    public var rms: Double { sqrt(residuals.map { $0 * $0 }.reduce(0, +) / Double(max(1, residuals.count))) }
    public var worst: (index: Int, residual: Double) {
        (predictionErrors ?? residuals).enumerated().max { $0.element < $1.element }.map { ($0.offset, $0.element) } ?? (0, 0)
    }

    init(calibration: Calibration, residuals: [Double], predictionErrors: [Double]? = nil) {
        self.calibration = calibration; self.residuals = residuals; self.predictionErrors = predictionErrors
    }
}

/// A thin-plate spline over the camera image: the smoothest surface that bends to the leftovers of the projective fit.
/// It is smoothed, not interpolating, so a capture taken a little off does not tug the whole mapping, and it is held
/// constant outside the area the captures cover.
struct CalibrationWarp: Codable, Equatable {
    var centers: [Point]
    var weightsX: [Double], weightsY: [Double]
    var affineX: [Double], affineY: [Double]
    var lower: Point, upper: Point

    static let smoothing = 2e-3

    private static func kernel(_ r: Double) -> Double { r > 1e-12 ? r * r * log(r) : 0 }

    static func fit(camera: [Point], offsets: [Point]) -> CalibrationWarp? {
        let n = camera.count, size = n + 3
        var a = [[Double]](repeating: [Double](repeating: 0, count: size + 2), count: size)
        for i in 0..<n {
            for j in 0..<n { a[i][j] = kernel(camera[i].distance(to: camera[j])) + (i == j ? smoothing : 0) }
            a[i][n] = 1; a[i][n + 1] = camera[i].x; a[i][n + 2] = camera[i].y
            a[n][i] = 1; a[n + 1][i] = camera[i].x; a[n + 2][i] = camera[i].y
            a[i][size] = offsets[i].x; a[i][size + 1] = offsets[i].y
        }
        for col in 0..<size {
            guard let pivot = (col..<size).max(by: { abs(a[$0][col]) < abs(a[$1][col]) }), abs(a[pivot][col]) > 1e-12 else { return nil }
            a.swapAt(col, pivot)
            let divisor = a[col][col]
            for j in col..<(size + 2) { a[col][j] /= divisor }
            for i in 0..<size where i != col {
                let factor = a[i][col]
                if factor == 0 { continue }
                for j in col..<(size + 2) { a[i][j] -= factor * a[col][j] }
            }
        }
        let wx = (0..<size).map { a[$0][size] }, wy = (0..<size).map { a[$0][size + 1] }
        guard wx.allSatisfy({ $0.isFinite }), wy.allSatisfy({ $0.isFinite }) else { return nil }
        let xs = camera.map(\.x), ys = camera.map(\.y)
        let margin = 0.05
        return CalibrationWarp(centers: camera, weightsX: Array(wx[0..<n]), weightsY: Array(wy[0..<n]),
                               affineX: Array(wx[n...]), affineY: Array(wy[n...]),
                               lower: Point(xs.min()! - margin, ys.min()! - margin), upper: Point(xs.max()! + margin, ys.max()! + margin))
    }

    func offset(at point: Point) -> Point {
        let p = Point(min(upper.x, max(lower.x, point.x)), min(upper.y, max(lower.y, point.y)))
        var x = affineX[0] + affineX[1] * p.x + affineX[2] * p.y
        var y = affineY[0] + affineY[1] * p.x + affineY[2] * p.y
        for (i, c) in centers.enumerated() {
            let k = Self.kernel(p.distance(to: c))
            x += weightsX[i] * k; y += weightsY[i] * k
        }
        return Point(x, y)
    }
}
