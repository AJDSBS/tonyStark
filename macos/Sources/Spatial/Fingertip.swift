import Foundation
import Perception

/// The index fingertip in the camera frame.
public struct FingertipEstimate: Equatable {
    /// Millimetres, at the tracker's own hand scale (multiply by the user's calibrated hand scale).
    public var position: Vec3
    /// Root-mean-square reprojection error of the hand fit, in pixels; large values mean an unreliable depth.
    public var reprojectionError: Double
    /// The fingertip's mirrored, normalized image position, as the 2D calibration uses it.
    public var image: Point
}

/// Places the hand in 3D. MediaPipe reports two things per joint: a 2D image position and a metric position
/// relative to the hand's centre (scaled to an average adult hand). Only the hand's translation is unknown, and it is
/// the least-squares solution of the 42 linear projection equations. The fingertip is then put on its own image ray
/// at its solved depth, which keeps the lateral position as precise as the 2D landmark.
///
/// The world landmarks share the sensor image's axes (x to the sensor's right, y down, z away from the camera), and
/// the image landmarks are mirrored, so the image is unmirrored first.
public enum FingertipLocator {
    public static func locate(_ hand: TrackedHand, intrinsics: CameraIntrinsics) -> FingertipEstimate? {
        guard let tipImage = hand.image["indexTip"], let tipWorld = hand.world["indexTip"] else { return nil }
        var ata = [Double](repeating: 0, count: 9), atb = [Double](repeating: 0, count: 3)
        var used: [(Point, Vec3)] = []
        for name in TrackedHand.jointNames {
            guard let image = hand.image[name], let world = hand.world[name], world.finite else { continue }
            let pixel = intrinsics.sensorPixel(mirrored: image)
            let xn = (pixel.x - intrinsics.principalX) / intrinsics.focalLength
            let yn = (pixel.y - intrinsics.principalY) / intrinsics.focalLength
            let w = Vec3(world) * 1000
            for (row, rhs) in [([1.0, 0.0, -xn], xn * w.z - w.x), ([0.0, 1.0, -yn], yn * w.z - w.y)] {
                for i in 0..<3 {
                    atb[i] += row[i] * rhs
                    for j in 0..<3 { ata[i * 3 + j] += row[i] * row[j] }
                }
            }
            used.append((pixel, w))
        }
        guard used.count >= 6, let t = LinearAlgebra.solveSPD(ata, atb, n: 3), t[2] > 50 else { return nil }
        let translation = Vec3(t[0], t[1], t[2])
        var squared = 0.0
        for (pixel, w) in used {
            let p = translation + w
            guard let projected = intrinsics.project(Point3D(p.x, p.y, p.z)) else { return nil }
            squared += pow(projected.distance(to: pixel), 2)
        }
        let depth = translation.z + tipWorld.z * 1000
        guard depth > 50 else { return nil }
        let tip = intrinsics.point(sensorPixel: intrinsics.sensorPixel(mirrored: tipImage), depth: depth)
        return FingertipEstimate(position: Vec3(tip), reprojectionError: sqrt(squared / Double(used.count)), image: tipImage)
    }
}
