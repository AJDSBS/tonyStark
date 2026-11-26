import Foundation
import Perception

public enum ScenarioKind: String, Codable {
    /// Must produce the expected commands.
    case positive
    /// Ordinary movement that must produce no command at all.
    case negative
}

/// What the scorecard measures on a scenario, in scenario time.
public enum MetricWindow {
    /// The hand stays still; cursor jitter is measured here.
    case hold(start: Double, end: Double)
    /// The hand moves continuously; motion-to-cursor latency is fitted here.
    case motion(start: Double, end: Double)
    /// A fast move from `start` to `end` followed by a hold until `settleEnd`.
    case flick(start: Double, end: Double, settleEnd: Double)
    /// An open palm follows a point at `palmAt`; the click should land where the fingertip was.
    case click(palmAt: Double)
}

/// The person holds the cursor on a display position between two scenario times.
public struct TargetVisit {
    public var start: Double
    public var end: Double
    /// Fractions of the display.
    public var display: Point
    public init(start: Double, end: Double, display: Point) { self.start = start; self.end = end; self.display = display }
}

public struct Scenario {
    public var name: String
    public var kind: ScenarioKind
    public var hands: [HandTimeline]
    public var duration: Double
    /// Command kinds the stream should produce, in order, with runs of cursor moves collapsed.
    public var expected: [String]
    public var window: MetricWindow?
    /// Places on the display the person means to put the cursor, for measuring how well the calibration lands it there.
    public var targets: [TargetVisit] = []

    public init(name: String, kind: ScenarioKind, hands: [HandTimeline], expected: [String], window: MetricWindow? = nil, tail: Double = 0.6) {
        self.name = name; self.kind = kind; self.hands = hands; self.expected = expected; self.window = window
        duration = (hands.map(\.time).max() ?? 0) + tail
    }
}

public struct ScenarioSpec {
    public let name: String
    public let kind: ScenarioKind
    public let make: (SensorProfile, inout SeededRandom) -> Scenario
}

extension ScenarioSpec {
    private static func positive(_ name: String, _ make: @escaping (SensorProfile, inout SeededRandom) -> Scenario) -> ScenarioSpec {
        ScenarioSpec(name: name, kind: .positive, make: make)
    }
    private static func negative(_ name: String, _ make: @escaping (SensorProfile, inout SeededRandom) -> Scenario) -> ScenarioSpec {
        ScenarioSpec(name: name, kind: .negative, make: make)
    }

    private static func aimStart(_ random: inout SeededRandom, margin: Double = 0.12) -> Point {
        Point(random.uniform(0.5 - margin, 0.5 + margin), random.uniform(0.5 - margin, 0.5 + margin))
    }

    /// A hand that points still for a second, which arms the cursor.
    private static func armed(at center: Point) -> HandTimeline {
        var hand = HandTimeline(pose: .point, center: center)
        hand.hold(1.0)
        return hand
    }

    /// Palm size in the units the clap detector uses (image height).
    private static func palmSize(_ profile: SensorProfile) -> Double {
        0.0942 * profile.handScale * profile.camera.focal * profile.camera.aspectRatio / profile.distance
    }

    // MARK: Aim paths

    static let hold = positive("aim.holdStill") { _, random in
        var hand = armed(at: aimStart(&random))
        hand.hold(2.0)
        return Scenario(name: "aim.holdStill", kind: .positive, hands: [hand], expected: ["moveCursor"], window: .hold(start: 1.2, end: 2.6))
    }

    private static func sweep(_ name: String, amplitude: Double, period: Double, cycles: Int) -> ScenarioSpec {
        positive(name) { _, random in
            let centre = aimStart(&random, margin: 0.04)
            let origin = Point(centre.x - amplitude, centre.y)
            var hand = armed(at: origin)
            let begin = hand.time
            hand.follow(period * Double(cycles)) { t in
                Point(origin.x + amplitude * (1 - cos(2 * .pi * t / period)), origin.y + 0.4 * amplitude * sin(2 * .pi * t / period))
            }
            hand.hold(0.4)
            return Scenario(name: name, kind: .positive, hands: [hand], expected: ["moveCursor"],
                            window: .motion(start: begin + 0.3, end: begin + period * Double(cycles)))
        }
    }
    static let sweepMedium = sweep("aim.sweepMedium", amplitude: 0.12, period: 2.4, cycles: 2)
    static let sweepFast = sweep("aim.sweepFast", amplitude: 0.18, period: 1.2, cycles: 3)

    static let circle = positive("aim.circle") { _, random in
        let centre = aimStart(&random, margin: 0.04)
        let radius = 0.11, period = 2.0
        var hand = armed(at: Point(centre.x + radius, centre.y))
        let begin = hand.time
        hand.follow(period * 2) { t in Point(centre.x + radius * cos(2 * .pi * t / period), centre.y + radius * sin(2 * .pi * t / period)) }
        hand.hold(0.4)
        return Scenario(name: "aim.circle", kind: .positive, hands: [hand], expected: ["moveCursor"],
                        window: .motion(start: begin + 0.3, end: begin + period * 2))
    }

    private static func flick(_ name: String, dx: Double, dy: Double, duration: Double) -> ScenarioSpec {
        positive(name) { _, random in
            let start = Point(0.5 - dx / 2 + random.uniform(-0.03, 0.03), 0.5 - dy / 2 + random.uniform(-0.03, 0.03))
            var hand = armed(at: start)
            hand.hold(0.4)
            let begin = hand.time
            hand.go(to: Point(start.x + dx, start.y + dy), over: duration)
            hand.hold(1.4)
            return Scenario(name: name, kind: .positive, hands: [hand], expected: ["moveCursor"],
                            window: .flick(start: begin, end: begin + duration, settleEnd: begin + duration + 1.4))
        }
    }
    static let flickRight = flick("aim.flickRight", dx: 0.36, dy: 0.0, duration: 0.14)
    static let flickDiagonal = flick("aim.flickDiagonal", dx: -0.28, dy: 0.22, duration: 0.12)
    static let flickShort = flick("aim.flickShort", dx: 0.08, dy: -0.04, duration: 0.09)

    /// Approach a small target, hold, then open the palm: the click must land on the target.
    static let clickTarget = positive("click.smallTarget") { _, random in
        let start = aimStart(&random, margin: 0.1)
        let target = Point(random.uniform(0.35, 0.65), random.uniform(0.35, 0.65))
        var hand = armed(at: start)
        hand.go(to: target, over: random.uniform(0.35, 0.6))
        hand.hold(0.7)
        let palmAt = hand.time
        hand.pose(.palm, hold: 0.45)
        return Scenario(name: "click.smallTarget", kind: .positive, hands: [hand], expected: ["moveCursor", "clickSelectingWindow"],
                        window: .click(palmAt: palmAt))
    }

    // MARK: Gestures

    static let palmClick = positive("gesture.palmClick") { _, random in
        var hand = armed(at: aimStart(&random))
        hand.pose(.palm, hold: 0.4)
        return Scenario(name: "gesture.palmClick", kind: .positive, hands: [hand], expected: ["moveCursor", "clickSelectingWindow"])
    }

    static let fistPalmFist = positive("gesture.fistPalmFist") { _, random in
        var hand = armed(at: aimStart(&random))
        hand.pose(.fist, hold: 0.45)
        hand.pose(.palm, hold: 0.35)
        hand.pose(.fist, hold: 0.45)
        return Scenario(name: "gesture.fistPalmFist", kind: .positive, hands: [hand], expected: ["moveCursor", "click"])
    }

    static let fistMinimize = positive("gesture.fistMinimize") { _, random in
        var hand = armed(at: aimStart(&random))
        hand.pose(.palm, hold: 0.4)
        hand.pose(.fist, hold: 0.5)
        return Scenario(name: "gesture.fistMinimize", kind: .positive, hands: [hand], expected: ["moveCursor", "clickSelectingWindow", "minimize"])
    }

    static let scroll = positive("gesture.twoFingerScroll") { _, random in
        let start = aimStart(&random, margin: 0.06)
        var hand = armed(at: start)
        hand.pose(.twoFingers, hold: 0.45)
        hand.go(to: Point(start.x, start.y - 0.14), over: 0.7)
        hand.pose(.relaxed, hold: 0.4)
        return Scenario(name: "gesture.twoFingerScroll", kind: .positive, hands: [hand], expected: ["moveCursor", "scroll"])
    }

    static let pinchDrag = positive("gesture.pinchDrag") { _, random in
        let start = aimStart(&random, margin: 0.06)
        var hand = armed(at: start)
        hand.pose(.pinch, hold: 0.4)
        hand.go(to: Point(start.x + 0.12, start.y + 0.06), over: 0.6)
        hand.hold(0.2)
        hand.pose(.relaxed, hold: 0.5)
        return Scenario(name: "gesture.pinchDrag", kind: .positive, hands: [hand], expected: ["moveCursor", "grab", "drag"])
    }

    private static func pair(_ pose: HandPoseBlend, at y: Double = 0.5) -> (HandTimeline, HandTimeline) {
        (HandTimeline(pose: pose, center: Point(0.3, y)), HandTimeline(pose: pose, center: Point(0.7, y)))
    }

    static let twoPalmsTwoFists = positive("gesture.twoPalmsTwoFists") { _, _ in
        var (left, right) = pair(.palm)
        left.hold(0.55); right.hold(0.55)
        left.pose(.fist, hold: 0.45); right.pose(.fist, hold: 0.45)
        return Scenario(name: "gesture.twoPalmsTwoFists", kind: .positive, hands: [left, right], expected: ["closeBrowserTab"])
    }

    static let fistsToPalms = positive("gesture.twoFistsTwoPalms") { _, _ in
        var (left, right) = pair(.fist)
        left.hold(0.55); right.hold(0.55)
        left.pose(.palm, hold: 0.45); right.pose(.palm, hold: 0.45)
        return Scenario(name: "gesture.twoFistsTwoPalms", kind: .positive, hands: [left, right], expected: ["missionControl"])
    }

    static let fistThenHeldPalm = positive("gesture.fistThenHeldPalm") { _, random in
        var hand = armed(at: aimStart(&random))
        hand.pose(.fist, hold: 0.45)
        hand.pose(.palm, hold: 1.4)
        return Scenario(name: "gesture.fistThenHeldPalm", kind: .positive, hands: [hand], expected: ["moveCursor", "missionControl"])
    }

    static let doubleClap = positive("gesture.doubleClap") { profile, random in
        let size = palmSize(profile), aspect = profile.camera.aspectRatio
        func centers(_ gap: Double) -> (Point, Point) {
            let half = gap * size / aspect / 2
            return (Point(0.5 - half, 0.5), Point(0.5 + half, 0.5))
        }
        let apart = centers(3.2), together = centers(0.6)
        var left = HandTimeline(pose: .palm, center: apart.0), right = HandTimeline(pose: .palm, center: apart.1)
        left.hold(0.5); right.hold(0.5)
        let closing = random.uniform(0.09, 0.13)
        for _ in 0..<2 {
            left.go(to: together.0, over: closing, moveEase: .smooth); right.go(to: together.1, over: closing, moveEase: .smooth)
            left.hold(0.06); right.hold(0.06)
            left.go(to: apart.0, over: 0.16, moveEase: .smooth); right.go(to: apart.1, over: 0.16, moveEase: .smooth)
            left.hold(0.04); right.hold(0.04)
        }
        left.hold(0.3); right.hold(0.3)
        return Scenario(name: "gesture.doubleClap", kind: .positive, hands: [left, right], expected: ["missionControl"])
    }

    // MARK: Negatives

    /// An idle hand: each finger curls and uncurls slowly around a half-closed rest pose, the palm drifts,
    /// and now and then the index finger taps up for about a third of a second.
    static let fidget = negative("negative.fidget") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 0.55))
        let rates = (0..<5).map { _ in random.uniform(0.25, 0.9) }, phases = (0..<5).map { _ in random.uniform(0, 2 * .pi) }
        let amplitudes = (0..<5).map { _ in random.uniform(0.08, 0.2) }
        let wander = (random.uniform(0.15, 0.4), random.uniform(0.1, 0.3), random.uniform(0, 2 * .pi))
        var taps: [Double] = []
        while (taps.last ?? 0) < 8 { taps.append((taps.last ?? 0) + random.uniform(2.0, 3.5)) }
        let duration = 10.0
        func digit(_ k: Int, _ t: Double) -> Double {
            min(0.72, max(0.22, 0.46 + amplitudes[k] * sin(2 * .pi * rates[k] * t + phases[k])))
        }
        hand.followPose(duration) { t in
            var pose = HandPoseBlend(thumb: digit(0, t), index: digit(1, t), middle: digit(2, t), ring: digit(3, t), little: digit(4, t))
            for tap in taps where t >= tap && t < tap + 0.36 {
                let u = (t - tap) / 0.36
                let lift = min(1, sin(u * .pi) * 2.2)
                pose.index = pose.index * (1 - lift) + 0.1 * lift
                pose.middle = max(pose.middle, 0.62); pose.ring = max(pose.ring, 0.62); pose.little = max(pose.little, 0.62)
            }
            return pose
        }
        hand.rewind(duration)
        hand.follow(duration) { t in Point(0.5 + 0.08 * sin(2 * .pi * wander.0 * t + wander.2), 0.55 + 0.06 * sin(2 * .pi * wander.1 * t)) }
        hand.go(to: Point(0.5, 1.2), over: 0.5)
        hand.absent(0.2)
        return Scenario(name: "negative.fidget", kind: .negative, hands: [hand], expected: [])
    }

    /// A hand rises to the face, rubs, and leaves, with a finger sometimes raised briefly.
    static let scratchFace = negative("negative.scratchFace") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 1.05))
        hand.absent(0.4)
        hand.go(pose: HandPoseBlend(thumb: 0.4, index: 0.45, middle: 0.5, ring: 0.55, little: 0.55), to: Point(0.5, 0.14), over: 0.7)
        var raisedLast = true
        for _ in 0..<10 {
            let target = Point(0.5 + random.uniform(-0.07, 0.07), 0.12 + random.uniform(-0.04, 0.06))
            var pose = HandPoseBlend(thumb: 0.4, index: random.uniform(0.4, 0.7), middle: random.uniform(0.4, 0.65),
                                     ring: random.uniform(0.45, 0.7), little: random.uniform(0.45, 0.7))
            let raised = !raisedLast && random.chance(0.25)
            if raised { pose.index = 0.05; pose.middle = 0.85; pose.ring = 0.85; pose.little = 0.85 }
            raisedLast = raised
            hand.go(pose: pose, to: target, over: random.uniform(0.2, 0.4), moveEase: .smooth)
        }
        hand.go(to: Point(0.5, 1.1), over: 0.6)
        hand.absent(0.5)
        return Scenario(name: "negative.scratchFace", kind: .negative, hands: [hand], expected: [])
    }

    /// An open hand waving side to side, hip height, for five seconds.
    static let wave = negative("negative.wave") { _, random in
        var hand = HandTimeline(pose: .palm, center: Point(0.5, 0.45))
        let frequency = random.uniform(1.4, 2.2), amplitude = random.uniform(0.08, 0.14)
        hand.follow(5) { t in Point(0.5 + amplitude * sin(2 * .pi * frequency * t), 0.45 + 0.03 * sin(2 * .pi * frequency * t * 0.5)) }
        hand.hold(0.3)
        return Scenario(name: "negative.wave", kind: .negative, hands: [hand], expected: [])
    }

    /// A loose hand crosses the frame toward a mouse below the camera and leaves.
    static let reachForMouse = negative("negative.reachForMouse") { _, random in
        var hand = HandTimeline(pose: .relaxed, center: Point(0.1, 0.7))
        hand.absent(0.5)
        hand.go(pose: HandPoseBlend(thumb: 0.5, index: 0.55, middle: 0.6, ring: 0.65, little: 0.7), to: Point(0.45, 0.65), over: 0.5, moveEase: .smooth)
        hand.go(to: Point(0.8, 0.95), over: 0.45)
        hand.go(pose: .fist, over: 0.3)
        hand.absent(0.6)
        hand.go(to: Point(0.85, 0.95), over: 0.01)
        hand.go(pose: .relaxed, to: Point(0.3, 0.7), over: 0.6)
        hand.absent(0.5)
        return Scenario(name: "negative.reachForMouse", kind: .negative, hands: [hand], expected: [])
    }

    /// Both hands hover low in the frame while the fingers tap.
    static let typing = negative("negative.typing") { _, random in
        var hands = [Point(0.32, 0.82), Point(0.68, 0.82)].map { HandTimeline(pose: HandPoseBlend(thumb: 0.5, index: 0.4, middle: 0.4, ring: 0.4, little: 0.4), center: $0) }
        let phases = (0..<8).map { _ in random.uniform(0, 2 * .pi) }, rates = (0..<8).map { _ in random.uniform(3, 7) }
        for index in hands.indices {
            hands[index].followPose(8) { t in
                func curl(_ finger: Int) -> Double {
                    let k = index * 4 + finger
                    return 0.42 + 0.17 * sin(2 * .pi * rates[k] * t + phases[k])
                }
                return HandPoseBlend(thumb: 0.5, index: curl(0), middle: curl(1), ring: curl(2), little: curl(3))
            }
        }
        return Scenario(name: "negative.typing", kind: .negative, hands: hands, expected: [])
    }

    public static let positives: [ScenarioSpec] = [
        hold, sweepMedium, sweepFast, circle, flickRight, flickDiagonal, flickShort, clickTarget,
        palmClick, fistPalmFist, fistMinimize, scroll, pinchDrag, twoPalmsTwoFists, doubleClap, fistsToPalms, fistThenHeldPalm
    ]
    public static let negatives: [ScenarioSpec] = [fidget, scratchFace, wave, reachForMouse, typing]
    public static let all = positives + negatives
}
