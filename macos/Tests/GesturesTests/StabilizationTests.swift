import XCTest
@testable import Gestures
import Perception

final class PoseStabilizerTests: XCTestCase {
    private func hand(_ pose: Pose, aim: Double = 0.5) -> HandSample { HandSample(pose: pose, aim: Point(aim, 0.3), anchor: Point(aim, 0.6)) }

    func testWithNoAllowanceEverySamplePassesThrough() {
        var stabilizer = PoseStabilizer()
        XCTAssertEqual(stabilizer.update(hand(.point), at: 0)?.pose, .point)
        XCTAssertEqual(stabilizer.update(hand(.fist), at: 0.04)?.pose, .fist)
        XCTAssertNil(stabilizer.update(nil, at: 0.08))
    }

    func testAOneFrameMisreadIsAbsorbedAndTheAimStaysWhereItWas() {
        var stabilizer = PoseStabilizer(); stabilizer.hold = 0.1
        _ = stabilizer.update(hand(.point, aim: 0.5), at: 0)
        let bridged = stabilizer.update(hand(.fist, aim: 0.9), at: 0.04)
        XCTAssertEqual(bridged?.pose, .point)
        XCTAssertEqual(bridged?.aim.x ?? 0, 0.5, accuracy: 1e-9, "a folded finger's tip is somewhere else")
    }

    func testANewPoseTakesOverOnceItHasPersisted() {
        var stabilizer = PoseStabilizer(); stabilizer.hold = 0.1
        _ = stabilizer.update(hand(.point), at: 0)
        _ = stabilizer.update(hand(.palm), at: 0.04)
        _ = stabilizer.update(hand(.palm), at: 0.08)
        XCTAssertEqual(stabilizer.update(hand(.palm), at: 0.16)?.pose, .palm)
    }

    func testAFlickerBetweenTwoPosesNeverSettlesOnEither() {
        var stabilizer = PoseStabilizer(); stabilizer.hold = 0.1
        _ = stabilizer.update(hand(.point), at: 0)
        for i in 1..<20 {
            let pose: Pose = i % 2 == 0 ? .palm : .fist
            XCTAssertEqual(stabilizer.update(hand(pose), at: Double(i) * 0.04)?.pose, .point)
        }
    }

    func testALostHandIsBridgedOnlyForTheGapAllowance() {
        var stabilizer = PoseStabilizer(); stabilizer.gapFill = 0.1
        _ = stabilizer.update(hand(.point), at: 0)
        XCTAssertEqual(stabilizer.update(nil, at: 0.06)?.pose, .point)
        XCTAssertNil(stabilizer.update(nil, at: 0.3))
        XCTAssertEqual(stabilizer.update(hand(.fist), at: 0.34)?.pose, .fist)
    }
}

final class DwellClickerTests: XCTestCase {
    func testAHeldPointerClicksOnceAfterTheDwellTime() {
        var dwell = DwellClicker(DwellConfig(seconds: 1))
        var clicks = 0
        for i in 0...60 where dwell.update(Point(100, 100), radius: 14, at: Double(i) * 0.05) { clicks += 1 }
        XCTAssertEqual(clicks, 1, "one click, not one per frame")
    }

    func testMovingRestartsTheDwell() {
        var dwell = DwellClicker(DwellConfig(seconds: 1))
        var clicks = 0
        for i in 0...40 where dwell.update(Point(100 + Double(i) * 30, 100), radius: 14, at: Double(i) * 0.05) { clicks += 1 }
        XCTAssertEqual(clicks, 0)
        XCTAssertLessThan(dwell.progress, 0.2)
    }

    func testAnotherClickNeedsTheCursorToLeaveTheArea() {
        var dwell = DwellClicker(DwellConfig(seconds: 0.5))
        var clicks = 0
        for i in 0...40 where dwell.update(Point(100, 100), radius: 14, at: Double(i) * 0.05) { clicks += 1 }
        for i in 41...80 where dwell.update(Point(400, 300), radius: 14, at: Double(i) * 0.05) { clicks += 1 }
        XCTAssertEqual(clicks, 2)
    }

    func testTheDwellTimeIsKeptInASaneRange() {
        XCTAssertEqual(DwellConfig(seconds: 0.01).seconds, 0.5)
        XCTAssertEqual(DwellConfig(seconds: 99).seconds, 3)
    }
}

final class TremorEstimatorTests: XCTestCase {
    private func run(frames: Int = 90, fps: Double = 30, position: (Double) -> Point) -> TremorEstimator {
        var estimator = TremorEstimator()
        for i in 0..<frames { let t = Double(i) / fps; estimator.update(position(t), at: t) }
        return estimator
    }

    func testAShakeAtSixHertzIsRecognized() {
        let estimator = run { t in Point(1000 + 12 * sin(2 * .pi * 6 * t), 600 + 9 * sin(2 * .pi * 6 * t + 1)) }
        XCTAssertGreaterThan(estimator.level, 0.5)
    }

    func testAStillHandWithTrackerNoiseIsNotATremor() {
        var state: UInt64 = 9
        func noise() -> Double {
            var sum = 0.0
            for _ in 0..<12 { state = state &* 6364136223846793005 &+ 1442695040888963407; sum += Double(state >> 40) / Double(1 << 24) }
            return sum - 6
        }
        let estimator = run(frames: 150) { _ in Point(1000 + noise() * 1.2, 600 + noise() * 1.2) }
        XCTAssertEqual(estimator.level, 0, accuracy: 0.05)
    }

    func testPurposefulSweepingIsNotATremor() {
        let estimator = run(frames: 150) { t in Point(1000 + 700 * sin(2 * .pi * 0.4 * t), 600 + 40 * sin(2 * .pi * 0.4 * t)) }
        XCTAssertEqual(estimator.level, 0, accuracy: 0.05)
    }

    func testAShakeOnOneAxisAloneIsStillSeen() {
        let estimator = run { t in Point(1000, 600 + 14 * sin(2 * .pi * 5 * t)) }
        XCTAssertGreaterThan(estimator.level, 0.4)
    }

    func testTheLevelFallsBackOnceTheShakeStops() {
        var estimator = TremorEstimator()
        for i in 0..<90 { let t = Double(i) / 30; estimator.update(Point(1000 + 14 * sin(2 * .pi * 6 * t), 600), at: t) }
        XCTAssertGreaterThan(estimator.level, 0.5)
        for i in 90..<400 { estimator.update(Point(1000, 600), at: Double(i) / 30) }
        XCTAssertLessThan(estimator.level, 0.15)
    }
}
