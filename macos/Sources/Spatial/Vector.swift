import Foundation
import Perception

/// A 3D vector or point in millimetres. Which frame it is in is part of the name of whatever holds it; see
/// README.md for the frames.
public struct Vec3: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public init(_ p: Point3D) { self.init(p.x, p.y, p.z) }

    public static let zero = Vec3(0, 0, 0)

    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static func * (s: Double, a: Vec3) -> Vec3 { a * s }
    public static func / (a: Vec3, s: Double) -> Vec3 { Vec3(a.x / s, a.y / s, a.z / s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }

    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 { Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    public var length: Double { sqrt(dot(self)) }
    public var normalized: Vec3 { let n = length; return n > 1e-12 ? self / n : self }
    public var finite: Bool { x.isFinite && y.isFinite && z.isFinite }
    public func distance(to b: Vec3) -> Double { (self - b).length }

    /// Angle in radians between two directions.
    public func angle(to b: Vec3) -> Double {
        atan2(cross(b).length, dot(b))
    }

    public static func mix(_ a: Vec3, _ b: Vec3, _ u: Double) -> Vec3 { a + (b - a) * u }
}

/// A 3 × 3 matrix stored by rows. As a rotation its columns are the rotated frame's axes.
public struct Mat3: Codable, Equatable, Sendable {
    public var r0: Vec3
    public var r1: Vec3
    public var r2: Vec3

    public init(rows r0: Vec3, _ r1: Vec3, _ r2: Vec3) { self.r0 = r0; self.r1 = r1; self.r2 = r2 }
    public init(columns c0: Vec3, _ c1: Vec3, _ c2: Vec3) {
        self.init(rows: Vec3(c0.x, c1.x, c2.x), Vec3(c0.y, c1.y, c2.y), Vec3(c0.z, c1.z, c2.z))
    }

    public static let identity = Mat3(rows: Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1))

    public var c0: Vec3 { Vec3(r0.x, r1.x, r2.x) }
    public var c1: Vec3 { Vec3(r0.y, r1.y, r2.y) }
    public var c2: Vec3 { Vec3(r0.z, r1.z, r2.z) }
    public var transposed: Mat3 { Mat3(rows: c0, c1, c2) }
    public var determinant: Double { r0.dot(r1.cross(r2)) }

    public static func * (m: Mat3, v: Vec3) -> Vec3 { Vec3(m.r0.dot(v), m.r1.dot(v), m.r2.dot(v)) }
    public static func * (a: Mat3, b: Mat3) -> Mat3 { Mat3(columns: a * b.c0, a * b.c1, a * b.c2) }

    /// Rodrigues: rotation by `|v|` radians about `v`.
    public static func rotation(_ v: Vec3) -> Mat3 {
        let angle = v.length
        guard angle > 1e-12 else {
            return Mat3(rows: Vec3(1, -v.z, v.y), Vec3(v.z, 1, -v.x), Vec3(-v.y, v.x, 1)).orthonormalized
        }
        let k = v / angle, c = cos(angle), s = sin(angle), t = 1 - c
        return Mat3(rows: Vec3(t * k.x * k.x + c, t * k.x * k.y - s * k.z, t * k.x * k.z + s * k.y),
                    Vec3(t * k.x * k.y + s * k.z, t * k.y * k.y + c, t * k.y * k.z - s * k.x),
                    Vec3(t * k.x * k.z - s * k.y, t * k.y * k.z + s * k.x, t * k.z * k.z + c))
    }

    /// The nearest rotation, by Gram-Schmidt on the columns.
    public var orthonormalized: Mat3 {
        let a = c0.normalized
        let b = (c1 - a * a.dot(c1)).normalized
        return Mat3(columns: a, b, a.cross(b))
    }
}

/// Small dense linear algebra for the solvers.
public enum LinearAlgebra {
    /// Solves `a x = b` for a symmetric positive-definite `a` (row-major, n × n) by Cholesky, or nil when it is not.
    public static func solveSPD(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        var l = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in 0...i {
                var sum = a[i * n + j]
                for k in 0..<j { sum -= l[i * n + k] * l[j * n + k] }
                if i == j {
                    guard sum > 1e-300, sum.isFinite else { return nil }
                    l[i * n + i] = sqrt(sum)
                } else {
                    l[i * n + j] = sum / l[j * n + j]
                }
            }
        }
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = b[i]
            for k in 0..<i { sum -= l[i * n + k] * y[k] }
            y[i] = sum / l[i * n + i]
        }
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = y[i]
            for k in (i + 1)..<n { sum -= l[k * n + i] * x[k] }
            x[i] = sum / l[i * n + i]
        }
        return x
    }

    /// The median, or nil for no values.
    public static func median(_ values: [Double]) -> Double? { quantile(values, 0.5) }

    public static func quantile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let position = q * Double(sorted.count - 1)
        let low = Int(position.rounded(.down)), high = min(sorted.count - 1, low + 1)
        return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
    }
}
