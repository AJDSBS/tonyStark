import Foundation
import Perception

extension SensorProfile {
    /// How large the palm (wrist to middle knuckle) looks, in image heights.
    public var palmSize: Double { 0.0942 * handScale * camera.focal * camera.aspectRatio / distance }
}

/// More of an ordinary day at a desk: the movements that come closest to the Stark gestures without being one. A hand
/// leaning toward the screen, a swat at a fly, a stretch, handing over a card, adjusting glasses, holding a sheet of paper
/// in both hands, waving after standing still, a palm held up for a moment. Each must produce no command.
extension ScenarioSpec {
    private static func ambient(_ name: String, _ make: @escaping (SensorProfile, inout SeededRandom) -> Scenario) -> ScenarioSpec {
        ScenarioSpec(name: name, kind: .negative, make: make)
    }

    /// A hand rises into view as an open palm and settles.
    private static func raisedPalm(at center: Point, from start: Point = Point(0.5, 1.15)) -> HandTimeline {
        var hand = HandTimeline(pose: .relaxed, center: start)
        hand.absent(0.3)
        hand.go(pose: .palm, to: center, over: 0.6)
        return hand
    }

    private static func lower(_ hand: inout HandTimeline) {
        hand.go(pose: .relaxed, to: Point(0.5, 1.15), over: 0.7)
        hand.absent(0.3)
    }

    /// Leaning toward the screen to read something: the whole body closes in, so the hand looks about a quarter larger over
    /// a second or two, slowly.
    static let leanIn = ambient("negative.leanIn") { _, random in
        var hand = raisedPalm(at: Point(random.uniform(0.4, 0.6), 0.5))
        hand.hold(random.uniform(0.8, 1.2))
        hand.go(depth: random.uniform(0.7, 0.8), over: random.uniform(1.4, 2.4))
        hand.hold(1.0)
        hand.go(depth: 1, over: 1.8)
        lower(&hand)
        return Scenario(name: "negative.leanIn", kind: .negative, hands: [hand], expected: [])
    }

    /// Swatting at a fly: out and straight back, twice, with no pause at the far end.
    static let swatFly = ambient("negative.swatFly") { profile, random in
        var hand = raisedPalm(at: Point(0.4, 0.45))
        hand.hold(random.uniform(0.8, 1.4))
        let reach = 2.4 * profile.palmSize / profile.camera.aspectRatio
        for _ in 0..<2 {
            hand.go(to: Point(0.4 + reach, 0.4), depth: 0.85, over: random.uniform(0.09, 0.14))
            hand.go(to: Point(0.4, 0.45), depth: 1, over: random.uniform(0.1, 0.16))
            hand.hold(random.uniform(0.15, 0.3))
        }
        hand.hold(0.4)
        lower(&hand)
        return Scenario(name: "negative.swatFly", kind: .negative, hands: [hand], expected: [])
    }

    /// Both arms up and apart, held, and down again.
    static let stretch = ambient("negative.stretch") { _, random in
        var left = raisedPalm(at: Point(0.3, 0.5), from: Point(0.3, 1.15)), right = raisedPalm(at: Point(0.7, 0.5), from: Point(0.7, 1.15))
        left.go(to: Point(0.1, 0.1), over: 1.4); right.go(to: Point(0.9, 0.1), over: 1.4)
        left.hold(random.uniform(1, 2)); right.hold(random.uniform(1, 2))
        left.go(to: Point(0.3, 0.5), over: 1.0); right.go(to: Point(0.7, 0.5), over: 1.0)
        left.hold(0.3); right.hold(0.3)
        lower(&left); lower(&right)
        return Scenario(name: "negative.stretch", kind: .negative, hands: [left, right], expected: [])
    }

    /// Passing a card or a pen: a pinch that rises and sweeps to the side and lets go.
    static let handOver = ambient("negative.handOver") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.2, 1.1))
        hand.absent(0.3)
        hand.go(pose: .pinch, to: Point(0.3, 0.6), over: 0.7)
        hand.hold(random.uniform(0.4, 0.9))
        hand.go(to: Point(0.8, 0.45), depth: 0.8, over: random.uniform(0.18, 0.3))
        hand.hold(0.4)
        hand.go(pose: .relaxed, over: 0.2)
        hand.hold(0.3)
        hand.go(to: Point(0.9, 1.1), depth: 1, over: 0.6)
        hand.absent(0.4)
        return Scenario(name: "negative.handOver", kind: .negative, hands: [hand], expected: [])
    }

    /// A thumb and finger at the temple, small nudges, and away.
    static let adjustGlasses = ambient("negative.adjustGlasses") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 1.1))
        hand.absent(0.3)
        hand.go(pose: .pinch, to: Point(0.5, 0.16), over: 0.7)
        for _ in 0..<5 {
            hand.go(to: Point(0.5 + random.uniform(-0.03, 0.03), 0.16 + random.uniform(-0.03, 0.03)), over: random.uniform(0.2, 0.4), moveEase: .smooth)
        }
        hand.go(pose: .relaxed, to: Point(0.5, 1.1), over: 0.7)
        hand.absent(0.4)
        return Scenario(name: "negative.adjustGlasses", kind: .negative, hands: [hand], expected: [])
    }

    /// One hand rubs the face while the other pinches something (a pen, a phone) low in the frame.
    static let faceRubWhileHolding = ambient("negative.faceRubWhileHolding") { _, random in
        var rub = HandTimeline(pose: .relaxed, center: Point(0.6, 1.1))
        var hold = HandTimeline(pose: .relaxed, center: Point(0.3, 1.1))
        rub.absent(0.3); hold.absent(0.3)
        rub.go(pose: HandPoseBlend(thumb: 0.4, index: 0.5, middle: 0.5, ring: 0.55, little: 0.55), to: Point(0.6, 0.14), over: 0.7)
        hold.go(pose: .pinch, to: Point(0.3, 0.7), over: 0.7)
        for _ in 0..<6 {
            rub.go(to: Point(0.6 + random.uniform(-0.06, 0.06), 0.13 + random.uniform(-0.03, 0.05)), over: random.uniform(0.2, 0.4), moveEase: .smooth)
            hold.go(to: Point(0.3 + random.uniform(-0.02, 0.02), 0.7 + random.uniform(-0.02, 0.02)), over: random.uniform(0.2, 0.4), moveEase: .smooth)
        }
        rub.go(pose: .relaxed, to: Point(0.6, 1.1), over: 0.7); hold.go(pose: .relaxed, to: Point(0.3, 1.1), over: 0.7)
        rub.absent(0.4); hold.absent(0.4)
        return Scenario(name: "negative.faceRubWhileHolding", kind: .negative, hands: [rub, hold], expected: [])
    }

    /// Holding a sheet of paper in both hands, shifting it a little and putting it down.
    static let holdPaper = ambient("negative.holdPaper") { _, random in
        var left = HandTimeline(pose: .relaxed, center: Point(0.3, 1.1)), right = HandTimeline(pose: .relaxed, center: Point(0.7, 1.1))
        left.absent(0.3); right.absent(0.3)
        left.go(pose: .pinch, to: Point(0.35, 0.6), over: 0.7); right.go(pose: .pinch, to: Point(0.65, 0.6), over: 0.7)
        let drift = random.uniform(0.02, 0.05)
        left.go(to: Point(0.35 - drift, 0.6 + drift * 0.3), over: 3.0, moveEase: .linear)
        right.go(to: Point(0.65 + drift, 0.6 - drift * 0.3), over: 3.0, moveEase: .linear)
        left.hold(0.4); right.hold(0.4)
        left.go(pose: .relaxed, over: 0.3); right.go(pose: .relaxed, over: 0.3)
        left.hold(0.3); right.hold(0.3)
        left.go(to: Point(0.3, 1.1), over: 0.7); right.go(to: Point(0.7, 1.1), over: 0.7)
        left.absent(0.4); right.absent(0.4)
        return Scenario(name: "negative.holdPaper", kind: .negative, hands: [left, right], expected: [])
    }

    /// Holds still, then starts to wave hello.
    static let waveAfterStill = ambient("negative.waveAfterStill") { _, random in
        var hand = raisedPalm(at: Point(0.5, 0.45))
        hand.hold(random.uniform(1.2, 2.0))
        let frequency = random.uniform(1.4, 2.2), amplitude = random.uniform(0.1, 0.16)
        hand.follow(2.6) { t in Point(0.5 + amplitude * sin(2 * .pi * frequency * t), 0.45) }
        hand.hold(0.4)
        lower(&hand)
        return Scenario(name: "negative.waveAfterStill", kind: .negative, hands: [hand], expected: [])
    }

    /// A palm raised for a moment ("hold on"), held with a little sway, and lowered.
    static let palmHold = ambient("negative.palmHold") { _, random in
        var hand = raisedPalm(at: Point(0.5, 0.4))
        hand.follow(random.uniform(2.5, 4.5)) { t in Point(0.5 + 0.012 * sin(1.3 * t), 0.4 + 0.01 * sin(0.9 * t + 1)) }
        lower(&hand)
        return Scenario(name: "negative.palmHold", kind: .negative, hands: [hand], expected: [])
    }

    /// A loose hand comes in from the side, opens as it nears the camera on its way to something beyond it, and leaves.
    static let reachPastCamera = ambient("negative.reachPastCamera") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(-0.05, 0.6))
        hand.absent(0.3)
        hand.go(pose: HandPoseBlend(thumb: 0.2, index: 0.2, middle: 0.2, ring: 0.25, little: 0.25), to: Point(0.5, 0.5), depth: 0.65, over: random.uniform(0.5, 0.8))
        hand.go(to: Point(1.0, 0.45), depth: 0.8, over: random.uniform(0.4, 0.7))
        hand.go(pose: .relaxed, to: Point(1.15, 0.5), over: 0.3)
        hand.absent(0.5)
        return Scenario(name: "negative.reachPastCamera", kind: .negative, hands: [hand], expected: [])
    }

    /// The Stark near misses that need no display layout; the Stark scorecard adds the rest.
    public static let starkAmbient: [ScenarioSpec] = [
        leanIn, swatFly, stretch, handOver, adjustGlasses, faceRubWhileHolding, holdPaper, waveAfterStill, palmHold, reachPastCamera
    ]
}
