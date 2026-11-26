import Foundation
import Perception

/// Where one hand's own fingers switch between "extended" and "folded". The shipped values suit a
/// typical hand; a personal profile replaces them with ones measured from the user. Each array is
/// ordered index, middle, ring, little.
public struct PoseThresholds: Codable, Equatable {
    /// Reach (fingertip to wrist over knuckle to wrist) above which a finger counts as extended outright.
    public var extendedAbove: [Double]
    /// Reach above which a finger counts as extended when its joints are also straight.
    public var bentAbove: [Double]
    /// A fist needs every finger's reach below this.
    public var foldedBelow: [Double]

    public init(extendedAbove: [Double], bentAbove: [Double], foldedBelow: [Double]) {
        self.extendedAbove = extendedAbove; self.bentAbove = bentAbove; self.foldedBelow = foldedBelow
    }

    public static let standard = PoseThresholds(extendedAbove: Array(repeating: 1.35, count: 4),
                                                bentAbove: Array(repeating: 1.1, count: 4),
                                                foldedBelow: Array(repeating: 1.15, count: 4))

    /// Limits a fitted or adapted value can never leave, so a bad enrollment cannot make every hand a palm.
    public static let extendedRange = 1.12...1.6
    public static let bentRange = 1.02...1.22
    public static let foldedRange = 1.05...1.32

    public var isValid: Bool {
        [extendedAbove, bentAbove, foldedBelow].allSatisfy { $0.count == 4 && $0.allSatisfy { $0.isFinite } }
    }

    /// The same thresholds with every value pulled into its allowed range and ordered bent ≤ folded ≤ extended.
    public func clamped() -> PoseThresholds {
        var out = self
        for i in 0..<4 {
            out.extendedAbove[i] = min(Self.extendedRange.upperBound, max(Self.extendedRange.lowerBound, extendedAbove[i]))
            out.bentAbove[i] = min(Self.bentRange.upperBound, max(Self.bentRange.lowerBound, bentAbove[i]))
            out.foldedBelow[i] = min(Self.foldedRange.upperBound, max(Self.foldedRange.lowerBound, foldedBelow[i]))
            out.foldedBelow[i] = min(out.foldedBelow[i], out.extendedAbove[i] - 0.02)
            out.bentAbove[i] = min(out.bentAbove[i], out.foldedBelow[i])
        }
        return out
    }
}

/// What one hand looks like to the classifier, before any threshold is applied.
public struct PoseFeatures: Equatable {
    /// Fingertip reach for index, middle, ring and little, in 3D hand-centered coordinates.
    public var reach: [Double]
    /// Whether both of a finger's joints are nearly straight.
    public var straight: [Bool]
    /// Thumb tip to index tip and to middle tip, in hand sizes.
    public var thumbIndex: Double
    public var thumbMiddle: Double
    /// Index and middle tips are lifted away from the wrist, which separates a pinch from a fist.
    public var tipsLifted: Bool

    public init(reach: [Double], straight: [Bool], thumbIndex: Double, thumbMiddle: Double, tipsLifted: Bool) {
        self.reach = reach; self.straight = straight; self.thumbIndex = thumbIndex
        self.thumbMiddle = thumbMiddle; self.tipsLifted = tipsLifted
    }

    public var pinchDistance: Double { max(thumbIndex, thumbMiddle) }
}
