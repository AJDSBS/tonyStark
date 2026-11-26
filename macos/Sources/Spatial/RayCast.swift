import Foundation

/// A pointing ray in the camera frame: from the sighting eye through the fingertip.
public struct Ray: Equatable, Sendable {
    public var origin: Vec3
    /// Unit length.
    public var direction: Vec3

    public init(origin: Vec3, through point: Vec3) {
        self.origin = origin; direction = (point - origin).normalized
    }

    public init(origin: Vec3, direction: Vec3) {
        self.origin = origin; self.direction = direction.normalized
    }

    public func at(_ distance: Double) -> Vec3 { origin + direction * distance }
}

/// Where a ray meets one screen.
public struct ScreenHit: Equatable, Sendable {
    public var displayID: UInt32
    /// Millimetres along the ray.
    public var distance: Double
    /// Normalized position on the screen; outside 0...1 for a point on the plane beyond its edges.
    public var s: Double
    public var t: Double
    /// True when the ray meets the image area itself.
    public var inside: Bool
    /// Radians between the ray and the nearest point of the image area; 0 when inside.
    public var miss: Double
}

public enum RayCaster {
    /// Where `ray` meets `plane`'s infinite plane, or nil when it runs parallel, meets it behind the origin, or the
    /// origin is behind the screen.
    public static func intersect(_ ray: Ray, _ plane: ScreenPlane, displayID: UInt32 = 0) -> ScreenHit? {
        let denominator = ray.direction.dot(plane.inward)
        guard denominator > 1e-6, plane.isInFront(ray.origin) else { return nil }
        let distance = (plane.centre - ray.origin).dot(plane.inward) / denominator
        guard distance > 0 else { return nil }
        let p = ray.at(distance)
        let (s, t) = plane.normalized(p)
        let inside = (0...1).contains(s) && (0...1).contains(t)
        var miss = 0.0
        if !inside {
            let nearest = plane.point(s: min(1, max(0, s)), t: min(1, max(0, t)))
            miss = ray.direction.angle(to: nearest - ray.origin)
        }
        return ScreenHit(displayID: displayID, distance: distance, s: s, t: t, inside: inside, miss: miss)
    }

    /// The screen a ray points at: the nearest screen whose image area it meets. When it meets none, the screen whose
    /// edge it passes closest to, if that is within `gapTolerance` radians, with its position clamped onto the edge,
    /// so aiming into the gap between two monitors keeps the pointer on the nearer one. Nil when it points away from
    /// every screen.
    public static func pick(_ ray: Ray, screens: [(id: UInt32, plane: ScreenPlane)], gapTolerance: Double) -> ScreenHit? {
        let hits = screens.compactMap { intersect(ray, $0.plane, displayID: $0.id) }
        if let hit = hits.filter(\.inside).min(by: { $0.distance < $1.distance }) { return hit }
        guard var nearest = hits.min(by: { $0.miss < $1.miss }), nearest.miss <= gapTolerance else { return nil }
        nearest.s = min(1, max(0, nearest.s)); nearest.t = min(1, max(0, nearest.t))
        return nearest
    }
}
