import XCTest
import Gestures
import Perception

final class StarkGestureTests: XCTestCase {
    private let fps = 30.0

    private func frames(_ seconds: Double, from start: Double, _ body: (Double, Double) -> Void) -> Double {
        var t = start
        while t < start + seconds - 1e-9 { body(t, t - start); t += 1 / fps }
        return t
    }

    private func pinches(gap: Double, angle: Double = 0, size: Double = 0.1) -> [ClapHand] {
        let dx = gap * size / 2 * cos(angle), dy = gap * size / 2 * sin(angle)
        return [ClapHand(center: Point(0.5 - dx, 0.5 - dy), size: size, pose: .pinch),
                ClapHand(center: Point(0.5 + dx, 0.5 + dy), size: size, pose: .pinch)]
    }

    // MARK: Zoom and rotate

    func testSpreadingPinchedHandsZoomsInAndReleaseEnds() {
        var gesture = TransformGesture()
        var events: [TransformEvent] = []
        var t = frames(0.6, from: 0) { t, _ in if let e = gesture.update(pinches(gap: 4), at: t) { events.append(e) } }
        XCTAssertTrue(events.isEmpty, "holding still is not a transform")
        t = frames(0.5, from: t) { t, s in if let e = gesture.update(pinches(gap: 4 * exp(0.9 * s / 0.5)), at: t) { events.append(e) } }
        guard case .changed(let last)? = events.last else { return XCTFail("no zoom") }
        XCTAssertGreaterThan(last.totalZoom, 1.5)
        XCTAssertEqual(last.totalRotation, 0, accuracy: 0.05)
        XCTAssertTrue(gesture.isZooming)
        t = frames(0.4, from: t) { t, _ in if let e = gesture.update([], at: t) { events.append(e) } }
        XCTAssertEqual(events.last, .ended)
        XCTAssertFalse(gesture.isEngaged)
    }

    func testTurningTheLineBetweenHandsRotates() {
        var gesture = TransformGesture()
        var last: TransformUpdate?
        let t = frames(0.6, from: 0) { t, _ in _ = gesture.update(pinches(gap: 4), at: t) }
        _ = frames(0.5, from: t) { t, s in
            if case .changed(let u)? = gesture.update(pinches(gap: 4, angle: 0.9 * s / 0.5), at: t) { last = u }
        }
        XCTAssertNotNil(last)
        let turned = abs(last?.totalRotation ?? 0)
        XCTAssertTrue(turned > 0.4 && turned < 0.95, "the dead zone is not counted, so less than the 0.9 rad the hands turned: \(turned)")
        XCTAssertEqual(last?.totalZoom ?? 1, 1, accuracy: 0.05)
    }

    func testSlowDriftOfHeldHandsAndOtherPosesNeverTransform() {
        var gesture = TransformGesture()
        var events = 0
        var t = frames(0.5, from: 0) { t, _ in if gesture.update(pinches(gap: 4), at: t) != nil { events += 1 } }
        t = frames(4, from: t) { t, s in if gesture.update(pinches(gap: 4 + 1.0 * s / 4), at: t) != nil { events += 1 } }
        XCTAssertEqual(events, 0)
        var palms = TransformGesture()
        _ = frames(2, from: 0) { t, s in
            let hands = [ClapHand(center: Point(0.3 + s * 0.1, 0.5), size: 0.1, pose: .palm), ClapHand(center: Point(0.7, 0.5), size: 0.1, pose: .palm)]
            if palms.update(hands, at: t) != nil { events += 1 }
        }
        XCTAssertEqual(events, 0)
        XCTAssertFalse(palms.isEngaged)
    }

    // MARK: Palm push

    private func palm(_ x: Double, _ size: Double) -> ClapHand { ClapHand(center: Point(x, 0.5), size: size, pose: .palm) }

    func testPushedPalmFiresOnceWhenItStops() {
        var gesture = PalmPushGesture()
        var fired = 0
        var t = frames(1.5, from: 0) { t, _ in if gesture.update(palm(0.5, 0.1), at: t) { fired += 1 } }
        t = frames(0.25, from: t) { t, s in if gesture.update(palm(0.5, 0.1 * exp(0.7 * s / 0.25)), at: t) { fired += 1 } }
        _ = frames(0.6, from: t) { t, _ in if gesture.update(palm(0.5, 0.2), at: t) { fired += 1 } }
        XCTAssertEqual(fired, 1)
    }

    func testLeaningInAndSidewaysSwatsAreNotAPush() {
        var gesture = PalmPushGesture()
        var fired = 0
        var t = frames(1.5, from: 0) { t, _ in if gesture.update(palm(0.5, 0.1), at: t) { fired += 1 } }
        t = frames(2.0, from: t) { t, s in if gesture.update(palm(0.5, 0.1 * exp(0.25 * s / 2)), at: t) { fired += 1 } }
        _ = frames(1.0, from: t) { t, _ in if gesture.update(palm(0.5, 0.125), at: t) { fired += 1 } }
        XCTAssertEqual(fired, 0)
        var swat = PalmPushGesture()
        t = frames(1.5, from: 0) { t, _ in if swat.update(palm(0.5, 0.1), at: t) { fired += 1 } }
        _ = frames(0.6, from: t) { t, s in if swat.update(palm(0.5 + 0.3 * s / 0.3, 0.1 * exp(0.6 * s / 0.3)), at: t) { fired += 1 } }
        XCTAssertEqual(fired, 0)
    }

    // MARK: Space swipe

    func testSteadyPalmSweptSidewaysSwitchesSpaceOnceAndTheReturnStrokeDoesNot() {
        var gesture = SpaceSwipeGesture()
        var swipes: [SwipeDirection] = []
        var t = frames(1.6, from: 0) { t, _ in if let s = gesture.update(palm(0.3, 0.1), at: t) { swipes.append(s) } }
        t = frames(0.2, from: t) { t, s in if let d = gesture.update(palm(0.3 + 0.4 * s / 0.2, 0.1), at: t) { swipes.append(d) } }
        t = frames(0.6, from: t) { t, _ in if let d = gesture.update(palm(0.7, 0.1), at: t) { swipes.append(d) } }
        XCTAssertEqual(swipes, [.right])
        t = frames(0.2, from: t) { t, s in if let d = gesture.update(palm(0.7 - 0.4 * s / 0.2, 0.1), at: t) { swipes.append(d) } }
        _ = frames(0.6, from: t) { t, _ in if let d = gesture.update(palm(0.3, 0.1), at: t) { swipes.append(d) } }
        XCTAssertEqual(swipes, [.right], "the hand is not still again yet")
    }

    func testWavingNeverSwipes() {
        var gesture = SpaceSwipeGesture()
        var swipes = 0
        var t = frames(1.6, from: 0) { t, _ in if gesture.update(palm(0.5, 0.1), at: t) != nil { swipes += 1 } }
        t = frames(3, from: t) { t, s in if gesture.update(palm(0.5 + 0.4 * sin(2 * .pi * 1.8 * s), 0.1), at: t) != nil { swipes += 1 } }
        XCTAssertEqual(swipes, 0)
        var swat = SpaceSwipeGesture()
        t = frames(1.6, from: 0) { t, _ in if swat.update(palm(0.3, 0.1), at: t) != nil { swipes += 1 } }
        t = frames(0.12, from: t) { t, s in if swat.update(palm(0.3 + 0.3 * s / 0.12, 0.1), at: t) != nil { swipes += 1 } }
        _ = frames(0.15, from: t) { t, s in if swat.update(palm(0.6 - 0.3 * s / 0.15, 0.1), at: t) != nil { swipes += 1 } }
        XCTAssertEqual(swipes, 0)
    }

    // MARK: Release stroke

    private func release(from start: Point, to end: Point, over seconds: Double, rest: Double = 0) -> ReleaseStroke? {
        var track = ReleaseTrack()
        _ = frames(seconds + rest, from: 0) { t, s in
            let f = min(1, s / seconds)
            track.add(Point(start.x + (end.x - start.x) * f, start.y + (end.y - start.y) * f), at: t)
        }
        return track.stroke(displayWidth: 1440, displayHeight: 900)
    }

    func testFastSidewaysAndUpwardReleasesAreStrokesAndEverythingElseIsADrop() {
        XCTAssertEqual(release(from: Point(500, 500), to: Point(1100, 510), over: 0.25)?.direction, .right)
        XCTAssertEqual(release(from: Point(900, 500), to: Point(300, 490), over: 0.25)?.direction, .left)
        XCTAssertEqual(release(from: Point(700, 700), to: Point(710, 150), over: 0.3)?.direction, .up)
        XCTAssertNil(release(from: Point(500, 500), to: Point(1100, 510), over: 2.0), "too slow")
        XCTAssertNil(release(from: Point(700, 150), to: Point(710, 700), over: 0.3), "down is a drop")
        XCTAssertNil(release(from: Point(500, 500), to: Point(900, 800), over: 0.25), "diagonal is ambiguous")
        XCTAssertNil(release(from: Point(500, 500), to: Point(1100, 510), over: 0.25, rest: 0.6), "the hand stopped before letting go")
    }

    // MARK: Radial menu

    func testRadialGeometryNamesTheWedgeClockwiseFromTwelve() {
        XCTAssertEqual(RadialGeometry.wedge(atDegrees: 0, count: 4), 0)
        XCTAssertEqual(RadialGeometry.wedge(atDegrees: 95, count: 4), 1)
        XCTAssertEqual(RadialGeometry.wedge(atDegrees: -80, count: 4), 3)
        XCTAssertEqual(RadialGeometry.wedge(atDegrees: 359, count: 6), 0)
        XCTAssertEqual(RadialGeometry.degrees(dx: 1, dy: 0), 90, accuracy: 1e-9)
        XCTAssertEqual(RadialGeometry.degrees(dx: 0, dy: -1), 0, accuracy: 1e-9)
        XCTAssertEqual(RadialGeometry.degrees(dx: -1, dy: 0), 270, accuracy: 1e-9)
    }

    func testPalmHeldAfterAimingOpensHighlightsAndAFistConfirms() {
        var gesture = RadialMenuGesture()
        var events: [RadialEvent] = []
        func feed(_ hand: ClapHand?, aiming: Bool = false, at t: Double) { events += gesture.update(hand, aiming: aiming, itemCount: 4, at: t) }
        var t = frames(1.0, from: 0) { t, _ in feed(ClapHand(center: Point(0.5, 0.5), size: 0.1, pose: .point), aiming: true, at: t) }
        t = frames(1.2, from: t) { t, _ in feed(palm(0.5, 0.1), at: t) }
        XCTAssertEqual(events.first, .opened)
        XCTAssertTrue(gesture.isOpen)
        t = frames(0.4, from: t) { t, s in feed(palm(0.5 + 0.12 * s / 0.4, 0.1), at: t) }
        XCTAssertEqual(events.last, .highlighted(1))
        _ = frames(0.4, from: t) { t, _ in feed(ClapHand(center: Point(0.62, 0.5), size: 0.1, pose: .fist), at: t) }
        XCTAssertEqual(events.suffix(2), [.confirmed(1), .closed])
        XCTAssertFalse(gesture.isOpen)
    }

    func testPalmRaisedFromRestNeverOpensTheMenu() {
        var gesture = RadialMenuGesture()
        var events: [RadialEvent] = []
        _ = frames(3, from: 0) { t, _ in events += gesture.update(palm(0.5, 0.1), aiming: false, itemCount: 4, at: t) }
        XCTAssertEqual(events, [])
    }
}
