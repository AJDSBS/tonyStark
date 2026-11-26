import Foundation

public struct Point: Codable, Equatable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public func distance(to p: Point) -> Double { hypot(x - p.x, y - p.y) }
}

public struct Point3D: Equatable {
    public let x: Double, y: Double, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public var finite: Bool { x.isFinite && y.isFinite && z.isFinite }
    public func distance(to p: Point3D) -> Double { sqrt(pow(x - p.x, 2) + pow(y - p.y, 2) + pow(z - p.z, 2)) }
}
