import Foundation

/// A pinhole model of one camera, in pixels of the unmirrored sensor image.
///
/// The camera frame has its origin at the optical centre, +x toward increasing sensor-image x (the camera's
/// right, which is the user's left when they face it), +y toward increasing image y (down) and +z out of
/// the lens toward the scene. It is right-handed. Lengths that use it are in millimetres.
///
/// Trackers report mirrored, normalized image coordinates (see `TrackedHand.image`); `sensorPixel(mirrored:)`
/// undoes the mirror, so nothing else in the pipeline has to remember it.
public struct CameraIntrinsics: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double
    /// Focal length in pixels; the same in both axes (square pixels).
    public var focalLength: Double
    public var principalX: Double
    public var principalY: Double

    public init(width: Double, height: Double, focalLength: Double, principalX: Double? = nil, principalY: Double? = nil) {
        self.width = width; self.height = height; self.focalLength = focalLength
        self.principalX = principalX ?? width / 2; self.principalY = principalY ?? height / 2
    }

    /// From the horizontal field of view in degrees, with the principal point at the image centre.
    public init(width: Double, height: Double, horizontalFOVDegrees: Double) {
        self.init(width: width, height: height, focalLength: width / 2 / tan(horizontalFOVDegrees * .pi / 360))
    }

    /// Mac cameras do not report their field of view, so this is assumed until calibration refines the depth scale.
    /// Built-in FaceTime cameras measure roughly 60 to 75 degrees across.
    public static let assumedHorizontalFOVDegrees = 68.0

    public static func assumed(width: Double, height: Double) -> CameraIntrinsics {
        CameraIntrinsics(width: width, height: height, horizontalFOVDegrees: assumedHorizontalFOVDegrees)
    }

    public var horizontalFOVDegrees: Double { 2 * atan(width / 2 / focalLength) * 180 / .pi }

    /// Sensor pixel of a mirrored, normalized tracker coordinate.
    public func sensorPixel(mirrored p: Point) -> Point { Point((1 - p.x) * width, p.y * height) }

    /// Mirrored, normalized tracker coordinate of a sensor pixel.
    public func mirrored(sensorPixel p: Point) -> Point { Point(1 - p.x / width, p.y / height) }

    /// The camera-frame direction through a sensor pixel, scaled so its z is 1.
    public func ray(sensorPixel p: Point) -> Point3D {
        Point3D((p.x - principalX) / focalLength, (p.y - principalY) / focalLength, 1)
    }

    /// The camera-frame point on the ray through a sensor pixel at depth `z`.
    public func point(sensorPixel p: Point, depth z: Double) -> Point3D {
        let r = ray(sensorPixel: p)
        return Point3D(r.x * z, r.y * z, z)
    }

    /// Sensor pixel of a camera-frame point, or nil behind the camera.
    public func project(_ p: Point3D) -> Point? {
        guard p.z > 1e-9 else { return nil }
        return Point(principalX + focalLength * p.x / p.z, principalY + focalLength * p.y / p.z)
    }
}
