import Foundation
import Perception

public enum LightingQuality: String, Codable {
    case unknown, good, dim, backlit, harsh, flickering
}

/// What the lighting is, what to tell the user, and how the pipeline should compensate.
public struct LightingAssessment: Equatable {
    public var quality: LightingQuality
    /// 1 for light a tracker likes, falling toward 0 as it gets worse.
    public var score: Double
    public var advice: String?
    /// Seconds a new pose must persist (see `PoseStabilizer`) and a lost hand is bridged, in this light.
    public var poseHold: Double
    public var gapFill: Double
    /// Exposure compensation in stops the camera should apply, aimed at the hand rather than the room.
    public var exposureBias: Double

    public static let unknown = LightingAssessment(quality: .unknown, score: 1, advice: nil, poseHold: 0.05, gapFill: 0, exposureBias: 0)
}

/// Judges the light from camera statistics and decides how much extra patience the pipeline needs. A change of
/// verdict needs the evidence to hold for about a second, so one bright frame or a passing shadow does not flap it.
public struct LightingMonitor {
    public private(set) var assessment = LightingAssessment.unknown
    private var pending: LightingQuality = .unknown
    private var pendingSince = 0.0
    private var score = 1.0
    private var lastTime: Double?

    public init() {}

    public mutating func reset() { self = LightingMonitor() }

    static func classify(_ light: LightStats) -> LightingQuality {
        if light.banding > 0.06 { return .flickering }
        let hand = light.handLuma ?? light.meanLuma
        // A hand much darker than the room is a window or a lamp behind it.
        if light.meanLuma > 0.45, hand < 0.3, light.meanLuma - hand > 0.2 { return .backlit }
        if hand < 0.22 || light.meanLuma < 0.16 || light.crushed > 0.45 { return .dim }
        if light.clipped > 0.2 || hand > 0.9 { return .harsh }
        return .good
    }

    private static func assessment(for quality: LightingQuality, score: Double) -> LightingAssessment {
        switch quality {
        case .unknown, .good: return LightingAssessment(quality: quality, score: score, advice: nil, poseHold: 0.05, gapFill: 0, exposureBias: 0)
        case .dim: return LightingAssessment(quality: quality, score: score, advice: "It's dim. A lamp in front of you will make tracking steadier.",
                                             poseHold: 0.05, gapFill: 0.1, exposureBias: 1.0)
        case .backlit: return LightingAssessment(quality: quality, score: score, advice: "Light is behind your hand. Face a window or lamp, or close the blinds.",
                                                 poseHold: 0.05, gapFill: 0.08, exposureBias: 1.5)
        case .harsh: return LightingAssessment(quality: quality, score: score, advice: "The light is very bright on your hand. Soften it or turn away from direct sun.",
                                               poseHold: 0.05, gapFill: 0.06, exposureBias: -1.0)
        case .flickering: return LightingAssessment(quality: quality, score: score, advice: "The room light is flickering. Steadier light will help.",
                                                    poseHold: 0.05, gapFill: 0.08, exposureBias: 0)
        }
    }

    /// Feed every frame's light statistics (nil when the camera layer did not measure any).
    public mutating func update(_ light: LightStats?, at now: Double) {
        guard let light else { return }
        defer { lastTime = now }
        let observed = Self.classify(light)
        let hand = light.handLuma ?? light.meanLuma
        let instant = max(0, min(1, min(hand / 0.3, 1) * (1 - light.clipped) * (1 - min(1, light.banding * 5)) * (1 - 0.6 * light.crushed)))
        score += 0.1 * (instant - score)
        if observed == assessment.quality { pending = observed; pendingSince = now; assessment.score = score; return }
        if observed != pending { pending = observed; pendingSince = now }
        // The first reading is trusted at once; later changes must persist.
        if assessment.quality == .unknown || now - pendingSince >= 1.0 {
            assessment = Self.assessment(for: observed, score: score)
        } else {
            assessment.score = score
        }
    }
}
