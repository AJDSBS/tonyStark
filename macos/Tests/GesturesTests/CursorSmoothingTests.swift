import XCTest
import Perception
@testable import Gestures

final class CursorSmoothingTests: XCTestCase {
    private let parameters = OneEuroParameters(minCutoff: 1, beta: 0.01, derivativeCutoff: 4)

    // MARK: One Euro

    func testFirstSampleAndAnyTimeReversalPassStraightThrough() {
        var filter = OneEuroFilter2D(parameters)
        XCTAssertEqual(filter.update(Point(10, 20), at: 5), Point(10, 20))
        _ = filter.update(Point(12, 20), at: 5.03)
        XCTAssertEqual(filter.update(Point(50, 60), at: 4), Point(50, 60), "a clock that goes backwards restarts the filter")
        XCTAssertEqual(filter.update(Point(0, 0), at: 9), Point(0, 0), "a gap over half a second restarts the filter")
    }

    func testStillInputStaysPutAndNoiseIsAttenuated() {
        var filter = OneEuroFilter2D(OneEuroParameters(minCutoff: 1, beta: 0, derivativeCutoff: 4))
        var output: [Point] = []
        for i in 0..<300 {
            let noise = i % 2 == 0 ? 3.0 : -3.0
            output.append(filter.update(Point(100 + noise, 200 - noise), at: 1 + Double(i) / 30))
        }
        let tail = output.suffix(100)
        XCTAssertLessThan(tail.map { abs($0.x - 100) }.max()!, 0.6, "alternating ±3 px noise is reduced by a factor of five or more")
    }

    func testFasterMotionRaisesTheCutoffAndCutsLag() {
        func lag(speed: Double, beta: Double) -> Double {
            var filter = OneEuroFilter2D(OneEuroParameters(minCutoff: 1, beta: beta, derivativeCutoff: 8))
            var last = Point(0, 0), input = Point(0, 0)
            for i in 0..<60 {
                input = Point(speed * Double(i) / 60, 0)
                last = filter.update(input, at: 1 + Double(i) / 60)
            }
            return input.x - last.x
        }
        XCTAssertLessThan(lag(speed: 2000, beta: 0.05), lag(speed: 2000, beta: 0) * 0.3)
        XCTAssertEqual(OneEuroFilter2D(parameters).cutoff, 1)
    }

    func testDeadSpeedKeepsNoiseFromRaisingTheCutoff() {
        func cutoff(dead: Double) -> Double {
            var filter = OneEuroFilter2D(OneEuroParameters(minCutoff: 0.5, beta: 0.1, derivativeCutoff: 4, deadSpeed: dead))
            for i in 0..<120 { _ = filter.update(Point(i % 2 == 0 ? 2 : -2, 0), at: 1 + Double(i) / 30) }
            return filter.cutoff
        }
        XCTAssertGreaterThan(cutoff(dead: 0), 2)
        XCTAssertEqual(cutoff(dead: 400), 0.5, accuracy: 1e-9)
    }

    func testTheFilterTreatsAxesAlike() {
        var diagonal = OneEuroFilter2D(parameters), horizontal = OneEuroFilter2D(parameters)
        var d = Point(0, 0), h = Point(0, 0)
        for i in 0..<30 {
            let t = 1 + Double(i) / 30, s = 500 * Double(i) / 30
            d = diagonal.update(Point(s * 0.6, s * 0.8), at: t); h = horizontal.update(Point(s, 0), at: t)
        }
        XCTAssertEqual(hypot(d.x, d.y), h.x, accuracy: 1e-6)
    }

    // MARK: Acceleration

    func testGainCurveIsContinuousMonotonicAndPinnedAtItsEnds() {
        let curve = PointerAcceleration(minGain: 0.6, maxGain: 1.2, slowSpeed: 40, fastSpeed: 700)
        XCTAssertEqual(curve.gain(atSpeed: 0), 0.6); XCTAssertEqual(curve.gain(atSpeed: 40), 0.6)
        XCTAssertEqual(curve.gain(atSpeed: 700), 1.2); XCTAssertEqual(curve.gain(atSpeed: 9000), 1.2)
        var previous = curve.gain(atSpeed: 0)
        for speed in stride(from: 0.0, through: 800, by: 1) {
            let gain = curve.gain(atSpeed: speed)
            XCTAssertGreaterThanOrEqual(gain, previous - 1e-12)
            XCTAssertLessThan(gain - previous, 0.01, "no jumps at \(speed) pt/s")
            previous = gain
        }
        for speed in [0.0, 10, 500, 5000] { XCTAssertEqual(PointerAcceleration.off.gain(atSpeed: speed), 1) }
    }

    func testPointerSettlesOnTheInputAtRestWhateverTheGain() {
        var pointer = AcceleratedPointer(curve: PointerAcceleration(minGain: 0.5, maxGain: 1.3, slowSpeed: 50, fastSpeed: 600), leashTime: 0.1)
        var last = Point(0, 0)
        for i in 0..<30 { last = pointer.update(Point(Double(i) * 8, 0), speed: 240, at: 1 + Double(i) / 30) }
        XCTAssertLessThan(last.x, 29 * 8, "slow movement is scaled down")
        for i in 30..<90 { last = pointer.update(Point(232, 0), speed: 0, at: 1 + Double(i) / 30) }
        XCTAssertEqual(last.x, 232, accuracy: 0.01)
    }

    func testFastMovementIsPassedThroughInFullByTheDefaultCurve() {
        let curve = CursorSmoothingConfig.standard.acceleration
        XCTAssertEqual(curve.gain(atSpeed: 3000), 1)
        XCTAssertLessThan(curve.gain(atSpeed: 20), 0.75)
    }

    // MARK: Smoother

    private func run(_ smoother: inout CursorSmoother, speed: Double, seconds: Double, from start: Double = 1, x0: Double = 0.2) -> (CursorEstimate, Double) {
        var last = CursorEstimate(position: Point(0, 0), lead: Point(0, 0), lag: 0, deceleration: 0, leadLimit: 0)
        var t = start
        let frames = Int(seconds * 30)
        for i in 0...frames {
            t = start + Double(i) / 30
            last = smoother.update(Point(x0 + speed / 2560 * Double(i) / 30, 0.5), aspect: 0.5625, at: t)
        }
        return (last, t)
    }

    func testAStillHandIsNeverLookedAheadOf() {
        var smoother = CursorSmoother()
        let (estimate, _) = run(&smoother, speed: 0, seconds: 2)
        XCTAssertEqual(estimate.lead, Point(0, 0))
        XCTAssertEqual(estimate.lag, 0)
    }

    func testSteadyFastMotionLooksAheadAlongTheDirectionOfTravel() {
        var smoother = CursorSmoother()
        let (estimate, _) = run(&smoother, speed: 1500, seconds: 1)
        XCTAssertEqual(estimate.lead.x * 2560, 1500, accuracy: 150)
        XCTAssertEqual(estimate.lead.y, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(estimate.leadLimit, 0)
    }

    func testLookAheadIsOffWhenPredictionIsDisabled() {
        var config = CursorSmoothingConfig.standard
        config.prediction = .off
        var smoother = CursorSmoother(config)
        let (estimate, _) = run(&smoother, speed: 1500, seconds: 1)
        XCTAssertEqual(estimate.lead, Point(0, 0))
    }

    func testAHandThatStopsEndsTheLookAheadOnTheNextSample() {
        var smoother = CursorSmoother()
        let (moving, t) = run(&smoother, speed: 1500, seconds: 1)
        XCTAssertGreaterThan(moving.lead.x, 0)
        let stopped = smoother.update(Point(0.2 + 1500 / 2560, 0.5), aspect: 0.5625, at: t + 1.0 / 30)
        XCTAssertEqual(stopped.lead.x, 0, accuracy: 1e-9, "the raw speed is already zero")
    }

    func testRelativeSmoothingKeepsOnlyTheFilter() {
        var smoother = CursorSmoother()
        XCTAssertEqual(smoother.smooth(Point(0.3, 0.4), aspect: 0.5625, at: 1).x, 0.3, accuracy: 1e-12)
        let next = smoother.smooth(Point(0.31, 0.4), aspect: 0.5625, at: 1.033)
        XCTAssertGreaterThan(next.x, 0.3); XCTAssertLessThan(next.x, 0.31)
    }
}
