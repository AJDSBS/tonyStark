import Foundation
import Perception

/// A four-point projective mapping from camera image coordinates to normalized
/// desktop coordinates. This is calibrated 2D aiming, not measured camera depth.
public struct Calibration: Codable, Equatable {
    private let h: [Double]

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
        guard let fitted = Calibration(parameters: ata.map { $0[8] }, camera: camera) else { return nil }
        let residuals = zip(camera, desktop).map { p, q in fitted.map(p).map { $0.distance(to: q) } ?? .infinity }
        return CalibrationFit(calibration: fitted, residuals: residuals)
    }

    private init?(parameters: [Double], camera: [Point]) {
        guard parameters.count == 8, parameters.allSatisfy({ $0.isFinite }) else { return nil }
        h = parameters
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
        return Point(x, y)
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
    public var rms: Double { sqrt(residuals.map { $0 * $0 }.reduce(0, +) / Double(max(1, residuals.count))) }
    public var worst: (index: Int, residual: Double) {
        residuals.enumerated().max { $0.element < $1.element }.map { ($0.offset, $0.element) } ?? (0, 0)
    }
}
