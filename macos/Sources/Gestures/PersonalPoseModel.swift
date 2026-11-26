import Foundation
import Perception

/// The poses a user is asked to hold during enrollment. Each one fixes some fingers extended and some folded,
/// so together they show where this hand's own boundary between the two lies.
public enum EnrollmentPose: String, Codable, CaseIterable {
    case point, palm, fist, pinch

    public var prompt: String {
        switch self {
        case .point: return "Point with your index finger"
        case .palm: return "Open your hand, fingers apart"
        case .fist: return "Close your hand into a fist"
        case .pinch: return "Pinch thumb, index and middle fingertips together"
        }
    }
}

/// A measured personal profile: where this user's fingers switch between extended and folded, and how
/// close their pinch has to be.
public struct PersonalPoseProfile: Codable, Equatable {
    public var thresholds: PoseThresholds
    /// The pinch sensitivity that suits this hand, on the same scale as the app's slider.
    public var pinchSensitivity: Double
    /// Fingers whose extended and folded readings were too close to separate; they keep the shipped thresholds.
    public var unresolvedFingers: [String]

    public init(thresholds: PoseThresholds = .standard, pinchSensitivity: Double = 0.4, unresolvedFingers: [String] = []) {
        self.thresholds = thresholds; self.pinchSensitivity = pinchSensitivity; self.unresolvedFingers = unresolvedFingers
    }

    public static let standard = PersonalPoseProfile()
}

/// Collects labelled hand measurements and fits a personal profile. A typical hand lands close to the shipped
/// thresholds; a hand that cannot fully straighten or curl its fingers lands somewhere else, which is the point.
public struct PoseEnrollment {
    private var samples: [EnrollmentPose: [PoseFeatures]] = [:]

    public init() {}

    public func count(_ pose: EnrollmentPose) -> Int { samples[pose]?.count ?? 0 }

    public mutating func add(_ features: PoseFeatures, as pose: EnrollmentPose) {
        samples[pose, default: []].append(features)
    }

    /// The median reach of each finger across what has been collected for a pose; zeros when nothing has.
    public func medianReach(of pose: EnrollmentPose) -> [Double] {
        guard let all = samples[pose], !all.isEmpty else { return [0, 0, 0, 0] }
        return (0..<4).map { finger in all.map { $0.reach[finger] }.sorted()[all.count / 2] }
    }

    /// The value below which `fraction` of the values fall.
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, max(0, Int((fraction * Double(sorted.count - 1)).rounded())))]
    }

    /// How far apart the extended and folded readings must be before a boundary between them is trusted.
    static let minimumGap = 0.1
    /// Where each boundary sits between the user's folded readings (0) and their extended ones (1). The extended boundary
    /// is past halfway so that a relaxed, half-curled hand, which reads between the two, is not taken for an open one.
    static let bentShare = 0.15, foldedShare = 0.3, extendedShare = 0.55

    public func fit(minimumSamples: Int = 12) -> PersonalPoseProfile {
        var profile = PersonalPoseProfile()
        let names = ["index", "middle", "ring", "little"]
        for i in 0..<4 {
            var extended = (samples[.palm] ?? []).map { $0.reach[i] }
            if i == 0 { extended += (samples[.point] ?? []).map { $0.reach[0] } }
            var folded = (samples[.fist] ?? []).map { $0.reach[i] }
            if i > 0 { folded += (samples[.point] ?? []).map { $0.reach[i] } }
            guard extended.count >= minimumSamples, folded.count >= minimumSamples else { continue }
            // A boundary is placed between the weakest extended readings and the strongest folded ones.
            var low = Self.percentile(extended, 0.1), high = Self.percentile(folded, 0.9)
            if low - high < Self.minimumGap {
                // Fingers that cannot straighten or curl fully read close together and overlap a little; the middle of
                // each reading still separates them, with less margin.
                low = Self.percentile(extended, 0.5); high = Self.percentile(folded, 0.5)
            }
            let gap = low - high
            guard gap >= Self.minimumGap else { profile.unresolvedFingers.append(names[i]); continue }
            profile.thresholds.bentAbove[i] = high + Self.bentShare * gap
            profile.thresholds.foldedBelow[i] = high + Self.foldedShare * gap
            profile.thresholds.extendedAbove[i] = high + Self.extendedShare * gap
        }
        profile.thresholds = profile.thresholds.clamped()
        let pinched = (samples[.pinch] ?? []).map(\.pinchDistance)
        if pinched.count >= minimumSamples {
            var sensitivity = min(0.65, max(0.3, Self.percentile(pinched, 0.9) * 1.4))
            // Never so loose that an open hand or a point counts as a pinch.
            let apart = ((samples[.palm] ?? []) + (samples[.point] ?? [])).filter(\.tipsLifted).map(\.pinchDistance)
            if apart.count >= minimumSamples {
                let nearest = Self.percentile(apart, 0.05)
                if sensitivity > nearest * 0.85 { sensitivity = max(0.25, (Self.percentile(pinched, 0.9) + nearest) / 2) }
            }
            profile.pinchSensitivity = sensitivity
        }
        return profile
    }
}

/// Keeps a personal profile current while the user works. It learns only from poses the classifier already
/// recognized with confidence, so it follows slow change (tired fingers, a different posture) and never
/// invents a gesture; it cannot move a boundary more than `reach` from the enrolled one.
public struct PoseAdapter: Equatable {
    public private(set) var thresholds: PoseThresholds
    private let anchor: PoseThresholds
    private var extended: [Double?] = Array(repeating: nil, count: 4)
    private var folded: [Double?] = Array(repeating: nil, count: 4)
    /// Share of each new observation that enters the running mean.
    public var rate = 0.004
    public var reach = 0.12

    public init(base: PoseThresholds) { thresholds = base; anchor = base }

    public mutating func observe(_ features: PoseFeatures, pose: Pose) {
        switch pose {
        case .palm: for i in 0..<4 { extended[i] = Self.blend(extended[i], features.reach[i], rate) }
        case .fist: for i in 0..<4 { folded[i] = Self.blend(folded[i], features.reach[i], rate) }
        case .point:
            extended[0] = Self.blend(extended[0], features.reach[0], rate)
            for i in 1..<4 { folded[i] = Self.blend(folded[i], features.reach[i], rate) }
        default: return
        }
        refit()
    }

    private static func blend(_ mean: Double?, _ value: Double, _ rate: Double) -> Double {
        guard let mean else { return value }
        return mean + rate * (value - mean)
    }

    private mutating func refit() {
        var next = thresholds
        for i in 0..<4 {
            guard let high = extended[i], let low = folded[i], high - low >= PoseEnrollment.minimumGap else { continue }
            func bounded(_ value: Double, around base: Double) -> Double { min(base + reach, max(base - reach, value)) }
            next.bentAbove[i] = bounded(low + PoseEnrollment.bentShare * (high - low), around: anchor.bentAbove[i])
            next.foldedBelow[i] = bounded(low + PoseEnrollment.foldedShare * (high - low), around: anchor.foldedBelow[i])
            next.extendedAbove[i] = bounded(low + PoseEnrollment.extendedShare * (high - low), around: anchor.extendedAbove[i])
        }
        thresholds = next.clamped()
    }
}
