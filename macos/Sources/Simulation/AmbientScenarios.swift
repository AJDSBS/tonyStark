import Foundation
import Perception

/// What people do in front of a camera that is not a command: the five from Phase 1 and the rest of an ordinary day at a
/// desk. Each must produce no command. Weights say how often each happens, so a simulated hour is a plausible hour.
extension ScenarioSpec {
    private static func ambient(_ name: String, _ make: @escaping (SensorProfile, inout SeededRandom) -> Scenario) -> ScenarioSpec {
        ScenarioSpec(name: name, kind: .negative, make: make)
    }

    /// A hand holding a mug rises to the mouth, rests, and returns.
    static let drinking = ambient("negative.drinking") { _, random in
        let grip = HandPoseBlend(thumb: 0.2, index: 0.75, middle: 0.8, ring: 0.82, little: 0.85)
        var hand = HandTimeline(pose: .relaxed, center: Point(0.75, 1.1))
        hand.absent(0.3)
        hand.go(pose: grip, to: Point(0.6, 0.55), over: 0.8, moveEase: .smooth)
        hand.go(to: Point(0.5, 0.2), over: 0.7, moveEase: .smooth)
        hand.hold(random.uniform(1.2, 2.5))
        hand.go(to: Point(0.6, 0.6), over: 0.7, moveEase: .smooth)
        hand.go(pose: .relaxed, to: Point(0.75, 1.1), over: 0.8)
        hand.absent(0.4)
        return Scenario(name: "negative.drinking", kind: .negative, hands: [hand], expected: [])
    }

    /// A phone held low in one hand while the thumb swipes it.
    static let phone = ambient("negative.phone") { _, random in
        var hand = HandTimeline(pose: HandPoseBlend(thumb: 0.5, index: 0.78, middle: 0.8, ring: 0.82, little: 0.85), center: Point(0.4, 0.75))
        let rate = random.uniform(0.8, 1.6), phase = random.uniform(0, 2 * .pi)
        hand.followPose(7) { t in
            HandPoseBlend(thumb: 0.45 + 0.25 * sin(2 * .pi * rate * t + phase), index: 0.78, middle: 0.8, ring: 0.82, little: 0.85)
        }
        hand.rewind(7)
        hand.follow(7) { t in Point(0.4 + 0.02 * sin(0.7 * t), 0.75 + 0.02 * sin(0.5 * t + phase)) }
        hand.hold(0.3)
        return Scenario(name: "negative.phone", kind: .negative, hands: [hand], expected: [])
    }

    /// Talking with the hands: one hand moves around and loosens and tightens, sometimes with a finger up for a moment.
    static let gesticulate = ambient("negative.gesticulate") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 0.7))
        for _ in 0..<14 {
            var blend = HandPoseBlend(thumb: random.uniform(0.1, 0.7), index: random.uniform(0.15, 0.7), middle: random.uniform(0.1, 0.7),
                                      ring: random.uniform(0.1, 0.7), little: random.uniform(0.1, 0.7))
            if random.chance(0.15) { blend.index = 0.05; blend.middle = 0.85; blend.ring = 0.85; blend.little = 0.85 }
            hand.go(pose: blend, to: Point(random.uniform(0.25, 0.75), random.uniform(0.4, 0.85)), over: random.uniform(0.25, 0.6), moveEase: .smooth)
        }
        hand.hold(0.3)
        return Scenario(name: "negative.gesticulate", kind: .negative, hands: [hand], expected: [])
    }

    /// Both hands applaud: open palms meet and part at two or three beats a second.
    static let applause = ambient("negative.applause") { profile, random in
        let size = 0.0942 * profile.handScale * profile.camera.focal * profile.camera.aspectRatio / profile.distance
        let aspect = profile.camera.aspectRatio
        let rate = random.uniform(2, 3.2)
        func gap(_ t: Double) -> Double { 0.6 + 1.4 * (0.5 + 0.5 * cos(2 * .pi * rate * t)) }
        var left = HandTimeline(pose: .palm, center: Point(0.45, 0.5)), right = HandTimeline(pose: .palm, center: Point(0.55, 0.5))
        left.hold(0.4); right.hold(0.4)
        left.follow(3.5) { t in Point(0.5 - gap(t) * size / aspect / 2, 0.5) }
        right.follow(3.5) { t in Point(0.5 + gap(t) * size / aspect / 2, 0.5) }
        left.hold(0.4); right.hold(0.4)
        return Scenario(name: "negative.applause", kind: .negative, hands: [left, right], expected: [])
    }

    /// A hand goes up to the head and rubs it, with fingers spread.
    static let scratchHead = ambient("negative.scratchHead") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.55, 1.1))
        hand.absent(0.4)
        hand.go(pose: HandPoseBlend(thumb: 0.3, index: 0.3, middle: 0.35, ring: 0.4, little: 0.4), to: Point(0.5, 0.08), over: 0.8)
        for _ in 0..<8 {
            hand.go(to: Point(0.5 + random.uniform(-0.08, 0.08), 0.06 + random.uniform(0, 0.08)), over: random.uniform(0.2, 0.4), moveEase: .smooth)
        }
        hand.go(to: Point(0.55, 1.1), over: 0.7)
        hand.absent(0.4)
        return Scenario(name: "negative.scratchHead", kind: .negative, hands: [hand], expected: [])
    }

    /// Ambient activities with how often each happens, in tenths of a percent of a working day.
    public static let day: [(spec: ScenarioSpec, weight: Int)] = [
        (typing, 240), (reachForMouse, 150), (fidget, 190), (wave, 30), (scratchFace, 50), (scratchHead, 30),
        (drinking, 80), (phone, 90), (gesticulate, 100), (applause, 10),
        (leanIn, 60), (swatFly, 6), (stretch, 12), (handOver, 20), (adjustGlasses, 30), (faceRubWhileHolding, 15), (holdPaper, 25),
        (waveAfterStill, 20), (palmHold, 15), (reachPastCamera, 25)
    ]
}
