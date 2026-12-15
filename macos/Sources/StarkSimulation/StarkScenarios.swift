import Foundation
import Gestures
import Intent
import Perception
import Simulation

/// One scenario for the Stark scorecard: what the hands do, where, and what the engine should say about it.
struct StarkCase {
    var scenario: Scenario
    var session: ReplaySession
    /// The scenario time at which the user has finished the gesture, for measuring time to command.
    var completeAt: Double?
    /// Hologram events that must appear, in this order (other events may be between them).
    var events: [String] = []
}

public struct StarkSpec {
    public let name: String
    /// The grammar id of the gesture this exercises, or the gesture it is a near miss for.
    public let gesture: String
    public let kind: ScenarioKind
    let make: (SensorProfile, inout SeededRandom) -> StarkCase
}

extension HologramEvent {
    /// A short, comparable name: `radialHighlighted(2)`, `windowSent`, `spaceSwiped(right)`.
    var name: String {
        switch self {
        case .recognized(let id): return "recognized(\(id))"
        case .radialOpened: return "radialOpened"
        case .radialHighlighted(let index): return "radialHighlighted(\(index.map(String.init) ?? "none"))"
        case .radialConfirmed(let index): return "radialConfirmed(\(index))"
        case .radialClosed: return "radialClosed"
        case .windowLifted: return "windowLifted"
        case .windowMoved: return "windowMoved"
        case .windowSent: return "windowSent"
        case .windowTossed: return "windowTossed"
        case .windowDropped: return "windowDropped"
        case .transform: return "transform"
        case .transformEnded: return "transformEnded"
        case .dismissed: return "dismissed"
        case .spaceSwiped(let direction): return "spaceSwiped(\(direction.rawValue))"
        case .confirmationAsked: return "confirmationAsked"
        case .confirmationEnded(let confirmed): return "confirmationEnded(\(confirmed.map { $0 ? "yes" : "no" } ?? "none"))"
        case .helpShown: return "helpShown"
        case .helpHidden: return "helpHidden"
        case .voiceStatus: return "voiceStatus"
        }
    }

    /// Events only a Stark gesture produces. A window being lifted, moved or dropped also happens in an ordinary drag.
    var isStarkOutcome: Bool {
        switch self {
        case .recognized, .radialOpened, .windowSent, .windowTossed, .transform, .dismissed, .spaceSwiped: return true
        default: return false
        }
    }
}

enum StarkScenarios {
    private static func spec(_ name: String, _ gesture: String, _ kind: ScenarioKind, _ make: @escaping (SensorProfile, inout SeededRandom) -> StarkCase) -> StarkSpec {
        StarkSpec(name: name, gesture: gesture, kind: kind, make: make)
    }

    // MARK: Pieces

    /// Where the palm must be for the fingertip of an aiming hand to land inside the camera's aiming window: a hand close to the
    /// camera is large, and its fingertip is more than a palm size above its palm.
    private static func aimed(_ profile: SensorProfile, _ center: Point) -> Point {
        Point(center.x, max(center.y, 0.22 + 1.42 * profile.palmSize))
    }

    /// A hand that points still for a couple of seconds: long enough for the unified grammar, which wants a steady point, to arm.
    private static func armed(at center: Point) -> HandTimeline {
        var hand = HandTimeline(pose: .point, center: center)
        hand.hold(2.4)
        return hand
    }

    /// How far a palm of this profile can be pushed toward the camera before the hand no longer fits in the picture.
    private static func pushDepth(_ profile: SensorProfile, _ random: inout SeededRandom) -> Double {
        max(random.uniform(0.62, 0.72), profile.palmSize / 0.42)
    }

    /// A palm that rises into view and settles on `center`, for a hand that has not been aiming.
    private static func raisedPalm(at center: Point) -> HandTimeline {
        var hand = HandTimeline(pose: .relaxed, center: Point(center.x, 1.15))
        hand.absent(0.3)
        hand.go(pose: .palm, to: center, over: 0.6)
        return hand
    }

    /// Offsets in palm sizes as image fractions: a palm size is `profile.palmSize` image heights.
    private static func offset(_ sizesX: Double, _ sizesY: Double, _ profile: SensorProfile) -> Point {
        Point(sizesX * profile.palmSize / profile.camera.aspectRatio, sizesY * profile.palmSize)
    }

    /// Two hands that hold a pinch about `center`, `gap` palm sizes apart at `angle` radians (counter-clockwise on screen).
    private static func pinchPair(_ profile: SensorProfile, center: Point, gap: Double, angle: Double) -> (Point, Point) {
        let half = offset(gap / 2 * cos(angle), -gap / 2 * sin(angle), profile)
        return (Point(center.x - half.x, center.y - half.y), Point(center.x + half.x, center.y + half.y))
    }

    private static func transform(_ name: String, gesture: String, gapScale: Double, turn: Double) -> StarkSpec {
        spec(name, gesture, .positive) { profile, random in
            let center = Point(random.uniform(0.46, 0.54), random.uniform(0.46, 0.54))
            let gap = random.uniform(2.1, 2.5), duration = random.uniform(0.7, 1.1)
            let start = pinchPair(profile, center: center, gap: gap, angle: random.uniform(-0.1, 0.1))
            let end = pinchPair(profile, center: center, gap: gap * gapScale, angle: turn)
            var left = HandTimeline(pose: .relaxed, center: start.0), right = HandTimeline(pose: .relaxed, center: start.1)
            left.hold(0.3); right.hold(0.3)
            left.go(pose: .pinch, over: 0.15); right.go(pose: .pinch, over: 0.15)
            left.hold(0.6); right.hold(0.6)
            let began = left.time
            left.go(to: end.0, over: duration); right.go(to: end.1, over: duration)
            left.hold(0.4); right.hold(0.4)
            left.go(pose: .relaxed, over: 0.2); right.go(pose: .relaxed, over: 0.2)
            left.hold(0.5); right.hold(0.5)
            let scenario = Scenario(name: name, kind: .positive, hands: [left, right], expected: [gesture])
            return StarkCase(scenario: scenario, session: StarkSessions.single(), completeAt: began, events: ["recognized(\(gesture))", "transform", "transformEnded"])
        }
    }

    /// Grab a window, move it a little, then let go with a stroke of `dx` (as a share of the image width) and `dy` (of its height)
    /// that takes `duration` seconds and ends as the pinch opens.
    private static func release(_ name: String, gesture: String, session: ReplaySession, expected: [String], events: [String], kind: ScenarioKind,
                                dx: Double, dy: Double, duration: ClosedRange<Double>, start: Point = Point(0.5, 0.55)) -> StarkSpec {
        spec(name, gesture, kind) { profile, random in
            let origin = aimed(profile, Point(start.x + random.uniform(-0.04, 0.04), start.y + random.uniform(-0.03, 0.03)))
            var hand = armed(at: origin)
            hand.pose(.pinch, hold: 0.45)
            hand.go(to: Point(origin.x + dx * 0.15, origin.y + dy * 0.15), over: 0.3)
            hand.hold(0.2)
            let stroke = random.uniform(duration.lowerBound, duration.upperBound)
            hand.go(to: Point(origin.x + dx * 1.15, origin.y + dy * 1.15), over: stroke, moveEase: .smooth)
            hand.rewind(0.3 * stroke)
            let opening = hand.time
            hand.go(pose: .relaxed, over: 0.15)
            hand.hold(0.6)
            let scenario = Scenario(name: name, kind: kind, hands: [hand], expected: expected)
            return StarkCase(scenario: scenario, session: session, completeAt: opening, events: events)
        }
    }

    private static let grabbed = ["moveCursor", "grab", "drag"]

    // MARK: Positives

    static let zoomIn = transform("stark.zoomIn", gesture: "zoom", gapScale: 1.6, turn: 0)
    static let zoomOut = transform("stark.zoomOut", gesture: "zoom", gapScale: 0.55, turn: 0)
    static let rotateCounterClockwise = transform("stark.rotateCounterClockwise", gesture: "rotate", gapScale: 1, turn: 0.8)
    static let rotateClockwise = transform("stark.rotateClockwise", gesture: "rotate", gapScale: 1, turn: -0.8)

    static let flickRight = release("stark.flickRight", gesture: "flick", session: StarkSessions.pair(aimingAt: .left),
                                    expected: grabbed + ["moveWindowToDisplay"], events: ["windowLifted", "windowSent"], kind: .positive,
                                    dx: 0.26, dy: 0, duration: 0.11...0.16, start: Point(0.4, 0.55))
    static let flickLeft = release("stark.flickLeft", gesture: "flick", session: StarkSessions.pair(aimingAt: .right),
                                   expected: grabbed + ["moveWindowToDisplay"], events: ["windowLifted", "windowSent"], kind: .positive,
                                   dx: -0.26, dy: 0, duration: 0.11...0.16, start: Point(0.6, 0.55))
    static let toss = release("stark.toss", gesture: "toss", session: StarkSessions.single(),
                              expected: grabbed + ["closeGrabbedWindow"], events: ["windowLifted", "windowTossed"], kind: .positive,
                              dx: 0, dy: -0.34, duration: 0.11...0.16, start: Point(0.5, 0.65))

    static let palmPush = spec("stark.palmPush", "push", .positive) { profile, random in
        var hand = raisedPalm(at: Point(random.uniform(0.42, 0.58), max(random.uniform(0.4, 0.55), 0.6)))
        hand.hold(random.uniform(0.7, 1.1))
        let push = random.uniform(0.22, 0.4)
        hand.go(depth: pushDepth(profile, &random), over: push)
        let done = hand.time
        hand.hold(0.7)
        return StarkCase(scenario: Scenario(name: "stark.palmPush", kind: .positive, hands: [hand], expected: ["dismiss"]),
                         session: StarkSessions.single(), completeAt: done, events: ["recognized(push)", "dismissed"])
    }

    private static func swipe(_ name: String, direction: SwipeDirection) -> StarkSpec {
        spec(name, direction == .left ? "swipeLeft" : "swipeRight", .positive) { profile, random in
            let sign = direction == .left ? -1.0 : 1.0
            let length = random.uniform(2.6, 3.4) * profile.palmSize / profile.camera.aspectRatio
            let start = Point(0.5 - sign * length / 2 + random.uniform(-0.03, 0.03), random.uniform(0.4, 0.55))
            var hand = raisedPalm(at: start)
            hand.hold(random.uniform(0.7, 1.1))
            hand.go(to: Point(start.x + sign * length, start.y + random.uniform(-0.02, 0.02)), over: random.uniform(0.2, 0.34), moveEase: .smooth)
            let done = hand.time
            hand.hold(0.7)
            let result = direction == .left ? "switchSpace.left" : "switchSpace.right"
            return StarkCase(scenario: Scenario(name: name, kind: .positive, hands: [hand], expected: [result]), session: StarkSessions.single(),
                             completeAt: done, events: ["recognized(\(direction == .left ? "swipeLeft" : "swipeRight"))", "spaceSwiped(\(direction.rawValue))"])
        }
    }
    static let swipeRight = swipe("stark.swipeRight", direction: .right)
    static let swipeLeft = swipe("stark.swipeLeft", direction: .left)

    /// Aim, click with an open palm, keep it open until the menu appears, point the hand at wedge `index` and close the fist. The
    /// default menu is clockwise from the top: Mission Control, Next Space, Minimize, Close Tab, Previous Space, Dismiss.
    private static func radial(_ index: Int) -> StarkSpec {
        let commands = ["missionControl", "switchSpace.right", "minimize", "closeBrowserTab", "switchSpace.left", "dismiss"]
        let name = "stark.radial.\(RadialMenuItem.defaults[index].id)"
        return spec(name, "radialMenu", .positive) { profile, random in
            let origin = aimed(profile, Point(random.uniform(0.45, 0.55), random.uniform(0.45, 0.55)))
            var hand = armed(at: origin)
            hand.pose(.palm, hold: random.uniform(1.15, 1.4))
            let angle = Double(index) * 60 * .pi / 180
            let reach = min(random.uniform(0.95, 1.4) * profile.palmSize, 0.16)
            let target = Point(reach * sin(angle) / profile.camera.aspectRatio, -reach * cos(angle))
            hand.go(to: Point(origin.x + target.x, origin.y + target.y), over: random.uniform(0.3, 0.45))
            hand.hold(0.5)
            let done = hand.time
            hand.pose(.fist, hold: 0.55)
            hand.pose(.relaxed, hold: 0.4)
            return StarkCase(scenario: Scenario(name: name, kind: .positive, hands: [hand], expected: [commands[index]]),
                             session: StarkSessions.single(), completeAt: done,
                             events: ["recognized(radialMenu)", "radialOpened", "radialHighlighted(\(index))", "radialConfirmed(\(index))", "radialClosed"])
        }
    }
    static let radials = (0..<6).map(radial)

    static let radialCancelByPush = spec("stark.radial.cancelByPush", "radialMenu", .positive) { profile, random in
        let origin = aimed(profile, Point(0.5, 0.6))
        var hand = armed(at: origin)
        hand.pose(.palm, hold: 1.3)
        let angle = Double(random.int(0...5)) * 60 * .pi / 180
        let reach = min(1.1 * profile.palmSize, 0.16)
        let target = Point(reach * sin(angle) / profile.camera.aspectRatio, -reach * cos(angle))
        hand.go(to: Point(origin.x + target.x, origin.y + target.y), over: 0.35)
        hand.hold(random.uniform(0.6, 0.9))
        hand.go(depth: pushDepth(profile, &random), over: random.uniform(0.22, 0.4))
        let done = hand.time
        hand.hold(0.8)
        return StarkCase(scenario: Scenario(name: "stark.radial.cancelByPush", kind: .positive, hands: [hand], expected: []),
                         session: StarkSessions.single(), completeAt: done, events: ["radialOpened", "radialClosed"])
    }

    static let radialCancelByLoss = spec("stark.radial.cancelByLoss", "radialMenu", .positive) { profile, random in
        var hand = armed(at: aimed(profile, Point(0.5, 0.5)))
        hand.pose(.palm, hold: 1.3)
        hand.hold(0.4)
        let lost = hand.time
        hand.absent(1.2)
        hand.hold(0.2)
        return StarkCase(scenario: Scenario(name: "stark.radial.cancelByLoss", kind: .positive, hands: [hand], expected: []),
                         session: StarkSessions.single(), completeAt: lost, events: ["radialOpened", "radialClosed"])
    }

    static let positives: [StarkSpec] = [zoomIn, zoomOut, rotateCounterClockwise, rotateClockwise, flickRight, flickLeft, toss, palmPush, swipeRight, swipeLeft]
        + radials + [radialCancelByPush, radialCancelByLoss, swipeAndReturn]

    // MARK: Near misses

    private static func negative(_ name: String, _ gesture: String, session: @escaping () -> ReplaySession = { StarkSessions.single() },
                                 expected: [String] = [], _ make: @escaping (SensorProfile, inout SeededRandom) -> [HandTimeline]) -> StarkSpec {
        spec(name, gesture, .negative) { profile, random in
            let hands = make(profile, &random)
            return StarkCase(scenario: Scenario(name: name, kind: .negative, hands: hands, expected: expected), session: session())
        }
    }

    /// Two pinching hands that pull apart slowly, as when a held sheet is drawn taut.
    static let slowPullApart = negative("near.zoom.slowPullApart", "zoom") { profile, random in
        let start = pinchPair(profile, center: Point(0.5, 0.5), gap: 2.2, angle: 0)
        let end = pinchPair(profile, center: Point(0.5, 0.5), gap: 2.2 * random.uniform(1.25, 1.4), angle: random.uniform(-0.1, 0.1))
        var left = HandTimeline(pose: .relaxed, center: start.0), right = HandTimeline(pose: .relaxed, center: start.1)
        left.hold(0.3); right.hold(0.3)
        left.go(pose: .pinch, over: 0.15); right.go(pose: .pinch, over: 0.15)
        left.hold(0.6); right.hold(0.6)
        left.go(to: end.0, over: 3.5, moveEase: .linear); right.go(to: end.1, over: 3.5, moveEase: .linear)
        left.hold(0.4); right.hold(0.4)
        left.go(pose: .relaxed, over: 0.2); right.go(pose: .relaxed, over: 0.2)
        left.hold(0.5); right.hold(0.5)
        return [left, right]
    }

    static let pinchHeldStill = negative("near.zoom.pinchHeldStill", "zoom") { profile, random in
        let place = pinchPair(profile, center: Point(0.5, 0.5), gap: random.uniform(2, 2.8), angle: random.uniform(-0.2, 0.2))
        var left = HandTimeline(pose: .relaxed, center: place.0), right = HandTimeline(pose: .relaxed, center: place.1)
        left.hold(0.3); right.hold(0.3)
        left.go(pose: .pinch, over: 0.15); right.go(pose: .pinch, over: 0.15)
        left.hold(1.6); right.hold(1.6)
        left.go(pose: .relaxed, over: 0.2); right.go(pose: .relaxed, over: 0.2)
        left.hold(0.5); right.hold(0.5)
        return [left, right]
    }

    /// Both hands pinch and each moves on its own, the way two hands handle a sheet: one goes up while the other stays.
    static let pinchHandsPassing = negative("near.zoom.handsPassing", "zoom") { profile, random in
        var left = HandTimeline(pose: .relaxed, center: Point(0.25, 0.6)), right = HandTimeline(pose: .relaxed, center: Point(0.75, 0.6))
        left.hold(0.3); right.hold(0.3)
        left.go(pose: .pinch, over: 0.15); right.go(pose: .pinch, over: 0.15)
        left.hold(0.1); right.hold(0.1)
        left.go(to: Point(0.75, 0.55), over: 0.7, moveEase: .smooth); right.go(to: Point(0.25, 0.65), over: 0.7, moveEase: .smooth)
        left.hold(0.3); right.hold(0.3)
        left.go(pose: .relaxed, over: 0.2); right.go(pose: .relaxed, over: 0.2)
        left.hold(0.5); right.hold(0.5)
        return [left, right]
    }

    /// A window dragged across the screen slowly, then let go.
    static let slowDrift = release("near.flick.slowDrift", gesture: "flick", session: StarkSessions.pair(aimingAt: .left), expected: grabbed, events: [],
                                   kind: .negative, dx: 0.3, dy: 0, duration: 1.4...2.2, start: Point(0.35, 0.55))

    static let flickTowardNothing = release("near.flick.noDisplayOnThatSide", gesture: "flick", session: StarkSessions.pair(aimingAt: .left), expected: grabbed,
                                            events: [], kind: .negative, dx: -0.26, dy: 0, duration: 0.11...0.16, start: Point(0.6, 0.55))
    static let flickOnSingleDisplay = release("near.flick.singleDisplay", gesture: "flick", session: StarkSessions.single(), expected: grabbed,
                                              events: [], kind: .negative, dx: 0.26, dy: 0, duration: 0.11...0.16, start: Point(0.4, 0.55))
    static let downwardFling = release("near.toss.downwardFling", gesture: "toss", session: StarkSessions.single(), expected: grabbed, events: [],
                                       kind: .negative, dx: 0, dy: 0.32, duration: 0.11...0.16, start: Point(0.5, 0.4))
    static let slowLift = release("near.toss.slowLift", gesture: "toss", session: StarkSessions.single(), expected: grabbed, events: [],
                                  kind: .negative, dx: 0, dy: -0.3, duration: 1.0...1.6, start: Point(0.5, 0.65))
    static let diagonalFling = release("near.toss.diagonalFling", gesture: "toss", session: StarkSessions.pair(aimingAt: .left), expected: grabbed, events: [],
                                       kind: .negative, dx: 0.2, dy: -0.36, duration: 0.11...0.16, start: Point(0.4, 0.65))

    /// A palm that holds still and then is moved or pushed in a way that falls short of the gesture.
    private static func palmStroke(_ name: String, gesture: String, hold: ClosedRange<Double> = 0.8...1.2,
                                   _ stroke: @escaping (inout HandTimeline, SensorProfile, inout SeededRandom, Point) -> Void) -> StarkSpec {
        negative(name, gesture) { profile, random in
            let at = Point(random.uniform(0.42, 0.58), random.uniform(0.42, 0.52))
            var hand = raisedPalm(at: at)
            hand.hold(random.uniform(hold.lowerBound, hold.upperBound))
            stroke(&hand, profile, &random, at)
            hand.hold(0.8)
            hand.go(pose: .relaxed, to: Point(at.x, 1.15), over: 0.7)
            hand.absent(0.4)
            return [hand]
        }
    }

    static let slowSweep = palmStroke("near.swipe.slowSweep", gesture: "swipeRight") { hand, profile, random, at in
        let length = offset(3, 0, profile).x
        hand.go(to: Point(at.x + length, at.y), over: random.uniform(1.4, 2.2), moveEase: .linear)
    }
    static let shortSweep = palmStroke("near.swipe.shortSweep", gesture: "swipeRight") { hand, profile, random, at in
        hand.go(to: Point(at.x + offset(random.uniform(0.9, 1.3), 0, profile).x, at.y), over: 0.2)
    }
    static let sweepWithoutStillness = negative("near.swipe.noStillnessBefore", "swipeRight") { profile, random in
        let length = offset(3, 0, profile).x
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5 - length / 2, 1.15))
        hand.absent(0.3)
        hand.go(pose: .palm, to: Point(0.5 - length / 2, 0.45), over: 0.5)
        hand.go(to: Point(0.5 + length / 2, 0.45), over: random.uniform(0.2, 0.3), moveEase: .smooth)
        hand.hold(0.8)
        hand.go(pose: .relaxed, to: Point(0.5, 1.15), over: 0.7)
        hand.absent(0.4)
        return [hand]
    }
    /// A sweep, a beat, and straight back: the sweep fires once and the return stroke must not fire the other way.
    static let swipeAndReturn = spec("stark.swipeThenReturnStroke", "swipeRight", .positive) { profile, random in
        let length = random.uniform(2.6, 3.2) * profile.palmSize / profile.camera.aspectRatio
        let start = Point(0.5 - length / 2, 0.45)
        var hand = raisedPalm(at: start)
        hand.hold(1.0)
        hand.go(to: Point(start.x + length, start.y), over: 0.25, moveEase: .smooth)
        hand.hold(random.uniform(0.1, 0.25))
        hand.go(to: start, over: random.uniform(0.22, 0.4), moveEase: .smooth)
        hand.hold(0.8)
        hand.go(pose: .relaxed, to: Point(0.5, 1.15), over: 0.7)
        hand.absent(0.4)
        return StarkCase(scenario: Scenario(name: "stark.swipeThenReturnStroke", kind: .positive, hands: [hand], expected: ["switchSpace.right"]),
                         session: StarkSessions.single(), completeAt: nil, events: [])
    }
    static let pushTooSlow = palmStroke("near.push.leanIn", gesture: "push") { hand, profile, random, _ in
        hand.go(depth: pushDepth(profile, &random), over: random.uniform(1.4, 2.6))
    }
    static let pushTooShort = palmStroke("near.push.tooShort", gesture: "push") { hand, _, random, _ in
        hand.go(depth: random.uniform(0.86, 0.92), over: 0.3)
    }
    static let pushWithSideways = palmStroke("near.push.reachSideways", gesture: "push") { hand, profile, random, at in
        hand.go(to: Point(at.x + offset(2.2, 0.4, profile).x, at.y + offset(0, 0.4, profile).y), depth: pushDepth(profile, &random), over: random.uniform(0.25, 0.4))
    }
    static let pushStrikes = palmStroke("near.push.reachToTheScreen", gesture: "push") { hand, profile, random, _ in
        hand.go(depth: max(0.5, profile.palmSize / 0.45), over: random.uniform(1.1, 1.5))
    }
    static let waveBeforeStill = palmStroke("near.swipe.waveAfterHold", gesture: "swipeRight") { hand, profile, random, at in
        let amplitude = offset(1.2, 0, profile).x, frequency = random.uniform(1.4, 2.2)
        hand.follow(2.4) { t in Point(at.x + amplitude * sin(2 * .pi * frequency * t), at.y) }
    }
    /// Aim, click, and then the hand swings away to rest: an open palm that follows a click is not a swipe or a push.
    static let clickThenSwingAway = negative("near.swipe.afterClick", "swipeRight", expected: ["moveCursor", "clickSelectingWindow"]) { profile, random in
        let origin = aimed(profile, Point(0.45, 0.5))
        var hand = armed(at: origin)
        hand.pose(.palm, hold: 0.45)
        hand.go(to: Point(origin.x + offset(3, 0, profile).x, origin.y + 0.03), over: 0.25)
        hand.hold(0.5)
        hand.go(pose: .relaxed, to: Point(0.5, 1.15), over: 0.7)
        hand.absent(0.4)
        return [hand]
    }
    /// A palm held after a click for less than the menu's summon time, then closed.
    static let shortPalmAfterClick = negative("near.radial.shortHold", "radialMenu", expected: ["moveCursor", "clickSelectingWindow"]) { profile, random in
        var hand = armed(at: aimed(profile, Point(0.5, 0.5)))
        hand.pose(.palm, hold: random.uniform(0.5, 0.7))
        hand.pose(.relaxed, hold: 0.8)
        return [hand]
    }
    /// A held palm that is not a click's palm: nothing in the pose before it said "aim".
    static let freshPalmHeld = negative("near.radial.palmWithoutAim", "radialMenu") { _, random in
        var hand = raisedPalm(at: Point(0.5, 0.5))
        hand.follow(random.uniform(2.0, 3.0)) { t in Point(0.5 + 0.01 * sin(t), 0.5) }
        hand.go(pose: .relaxed, to: Point(0.5, 1.15), over: 0.7)
        hand.absent(0.4)
        return [hand]
    }

    static let negatives: [StarkSpec] = [
        slowPullApart, pinchHeldStill, pinchHandsPassing, slowDrift, flickTowardNothing, flickOnSingleDisplay, downwardFling, slowLift,
        diagonalFling, slowSweep, shortSweep, sweepWithoutStillness, pushTooSlow, pushTooShort, pushWithSideways, pushStrikes, waveBeforeStill,
        clickThenSwingAway, shortPalmAfterClick, freshPalmHeld
    ]
}
