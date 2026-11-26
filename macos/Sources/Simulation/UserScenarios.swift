import Foundation
import Gestures
import Perception

/// Scenarios written in the user's terms: where on the display they mean to put the cursor. The hand path is found
/// through the user's own pointing model, so a person with a short arm at a TV and a person at a notebook each move
/// the way their desk makes them move.
enum UserScenarios {
    private static func armed(at center: Point) -> HandTimeline {
        var hand = HandTimeline(pose: .point, center: center)
        hand.hold(1.0)
        return hand
    }

    static func holdStill(_ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        var hand = armed(at: user.pointing.palmCenter(forDisplay: Point(random.uniform(0.4, 0.6), random.uniform(0.4, 0.6))))
        // Seeing a shake and settling the filter takes a second or two of holding; the window starts after that.
        hand.hold(3.0)
        return Scenario(name: "user.holdStill", kind: .positive, hands: [hand], expected: ["moveCursor"], window: .hold(start: 2.5, end: 3.9))
    }

    static func sweep(_ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        let y = random.uniform(0.4, 0.6), period = 2.4
        func path(_ t: Double) -> Point {
            user.pointing.palmCenter(forDisplay: Point(0.3 + 0.2 * (1 - cos(2 * .pi * t / period)), y + 0.03 * sin(2 * .pi * t / period)))
        }
        var hand = armed(at: path(0))
        let begin = hand.time
        hand.follow(period * 2, path)
        hand.hold(0.4)
        return Scenario(name: "user.sweep", kind: .positive, hands: [hand], expected: ["moveCursor"], window: .motion(start: begin + 0.3, end: begin + period * 2))
    }

    /// Five places spread over the display, each held for a second.
    static func targets(_ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        let places = [Point(0.2, 0.25), Point(0.8, 0.25), Point(0.5, 0.5), Point(0.2, 0.75), Point(0.8, 0.75)]
        var hand = armed(at: user.pointing.palmCenter(forDisplay: places[0]))
        var visits: [TargetVisit] = []
        for (i, place) in places.enumerated() {
            if i > 0 { hand.go(to: user.pointing.palmCenter(forDisplay: place), over: 0.6) }
            let start = hand.time
            hand.hold(1.0)
            visits.append(TargetVisit(start: start, end: hand.time, display: place))
        }
        var scenario = Scenario(name: "user.targets", kind: .positive, hands: [hand], expected: ["moveCursor"])
        scenario.targets = visits
        return scenario
    }

    /// Hold on a spot, then open the palm: the click should land where the person meant.
    static func click(_ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        let start = Point(random.uniform(0.3, 0.7), random.uniform(0.3, 0.7))
        let target = Point(random.uniform(0.2, 0.8), random.uniform(0.2, 0.8))
        var hand = armed(at: user.pointing.palmCenter(forDisplay: start))
        hand.go(to: user.pointing.palmCenter(forDisplay: target), over: random.uniform(0.4, 0.7))
        hand.hold(0.7)
        let palmAt = hand.time
        hand.pose(.palm, hold: 0.45)
        var scenario = Scenario(name: "user.click", kind: .positive, hands: [hand], expected: ["moveCursor", "clickSelectingWindow"], window: .click(palmAt: palmAt))
        scenario.targets = [TargetVisit(start: palmAt - 0.3, end: palmAt, display: target)]
        return scenario
    }

    /// Point and hold still: a dwell click should follow.
    static func dwell(_ user: SyntheticUser, _ random: inout SeededRandom) -> Scenario {
        var hand = armed(at: user.pointing.palmCenter(forDisplay: Point(random.uniform(0.35, 0.65), random.uniform(0.35, 0.65))))
        hand.hold(2.2)
        return Scenario(name: "user.dwellClick", kind: .positive, hands: [hand], expected: ["moveCursor", "click"])
    }

    /// The gesture commands this user's grammar offers, as the specs that exercise them.
    static func gestureSpecs(for user: SyntheticUser) -> [ScenarioSpec] {
        if user.accessibility.oneHanded { return [.palmClick, .fistMinimize, .scroll, .pinchDrag, .fistThenHeldPalm] }
        return [.palmClick, .fistMinimize, .scroll, .pinchDrag, .twoPalmsTwoFists, .fistsToPalms]
    }
}
