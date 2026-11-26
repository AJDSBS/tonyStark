import Foundation
import Perception

/// Gesture shape is measured in estimated metric 3D coordinates. Screen aim
/// still comes from the current mirrored image; depth is never claimed to be
/// measured distance from the user to the display.
public struct SpatialHandGeometry {
    public let image: [String: Point]
    public let world: [String: Point3D]
    public init(image: [String: Point], world: [String: Point3D]) { self.image = image; self.world = world }

    private static let fingerNames = ["index", "middle", "ring", "little"]

    /// Raw measurements of the hand, or nil when too little of it resolved.
    public func features() -> PoseFeatures? {
        let names = ["wrist", "indexMCP", "indexPIP", "indexDIP", "indexTip", "middleMCP", "middlePIP", "middleDIP", "middleTip",
                     "ringMCP", "ringPIP", "ringDIP", "ringTip", "littleMCP", "littlePIP", "littleDIP", "littleTip", "thumbTip"]
        guard names.allSatisfy({ world[$0]?.finite == true }) else { return nil }
        let wrist = world["wrist"]!, scale = wrist.distance(to: world["middleMCP"]!)
        guard scale > 0.01, scale < 0.3 else { return nil }
        func angle(_ a: Point3D, _ b: Point3D, _ c: Point3D) -> Double {
            let u = Point3D(a.x - b.x, a.y - b.y, a.z - b.z)
            let v = Point3D(c.x - b.x, c.y - b.y, c.z - b.z)
            let length = u.distance(to: Point3D(0, 0, 0)) * v.distance(to: Point3D(0, 0, 0))
            guard length > 1e-8 else { return 0 }
            return acos(min(1, max(-1, (u.x * v.x + u.y * v.y + u.z * v.z) / length))) * 180 / .pi
        }
        var reach: [Double] = [], straight: [Bool] = []
        for finger in Self.fingerNames {
            let m = world[finger + "MCP"]!, p = world[finger + "PIP"]!, d = world[finger + "DIP"]!, t = world[finger + "Tip"]!
            reach.append(t.distance(to: wrist) / max(0.001, m.distance(to: wrist)))
            // A finger pointing down the lens is short in the image but keeps its 3D bone alignment.
            straight.append(angle(m, p, d) > 150 && angle(p, d, t) > 145)
        }
        let thumb = world["thumbTip"]!, index = world["indexTip"]!, middle = world["middleTip"]!
        return PoseFeatures(reach: reach, straight: straight,
                            thumbIndex: index.distance(to: thumb) / scale, thumbMiddle: middle.distance(to: thumb) / scale,
                            tipsLifted: index.distance(to: wrist) / scale > 1.05 && middle.distance(to: wrist) / scale > 1.05)
    }

    public func sample(pinchThreshold: Double = 0.4, retainingPinch: Bool = false,
                       thresholds: PoseThresholds = .standard) -> HandSample? {
        guard let features = features() else { return nil }
        return sample(features: features, pinchThreshold: pinchThreshold, retainingPinch: retainingPinch, thresholds: thresholds)
    }

    /// Classifies already-measured features; the engine uses it so one measurement serves both the
    /// classifier and the personal profile.
    public func sample(features f: PoseFeatures, pinchThreshold: Double = 0.4, retainingPinch: Bool = false,
                       thresholds t: PoseThresholds = .standard) -> HandSample? {
        guard let tip = image["indexTip"], let wristImage = image["wrist"], let middleImage = image["middleMCP"],
              [tip, wristImage, middleImage].allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        func extended(_ i: Int) -> Bool {
            f.reach[i] > t.extendedAbove[i] || (f.reach[i] > t.bentAbove[i] && f.straight[i])
        }
        let indexOpen = extended(0)
        let otherOpen = [extended(1), extended(2), extended(3)]
        let threshold = pinchThreshold * (retainingPinch ? 1.25 : 1)
        let pinch = f.thumbIndex < threshold && f.thumbMiddle < threshold && f.tipsLifted
        let pose: Pose
        if pinch { pose = .pinch }
        else if indexOpen && otherOpen.allSatisfy({ $0 }) { pose = .palm }
        else if indexOpen && otherOpen.allSatisfy({ !$0 }) { pose = .point }
        else if indexOpen && otherOpen == [true, false, false] { pose = .twoFingers }
        else if !indexOpen && otherOpen.allSatisfy({ !$0 }) && f.reach.indices.allSatisfy({ f.reach[$0] < t.foldedBelow[$0] }) { pose = .fist }
        else { pose = .other }
        return HandSample(pose: pose, aim: tip,
                          anchor: Point((wristImage.x + middleImage.x) / 2, (wristImage.y + middleImage.y) / 2))
    }
}
