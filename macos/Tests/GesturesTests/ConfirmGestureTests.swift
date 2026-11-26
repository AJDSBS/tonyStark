import XCTest
@testable import Gestures

final class ConfirmGestureTests: XCTestCase {
    private func run(_ gesture: inout ConfirmGesture, _ pose: Pose?, from start: Double, seconds: Double, fps: Double = 30) -> (ConfirmAnswer, Double)? {
        var t = start
        while t < start + seconds {
            if let answer = gesture.update(pose: pose, at: t) { return (answer, t) }
            t += 1 / fps
        }
        return nil
    }

    func testAnOpenPalmHeldLongEnoughConfirms() {
        var g = ConfirmGesture()
        g.begin(currentPose: nil)
        XCTAssertNil(run(&g, .palm, from: 0, seconds: 0.5))
        let result = run(&g, .palm, from: 0.5, seconds: 1)
        XCTAssertEqual(result?.0, .confirmed)
        XCTAssertFalse(g.isWaiting)
    }

    func testAFistHeldDeclines() {
        var g = ConfirmGesture()
        g.begin(currentPose: .point)
        XCTAssertEqual(run(&g, .fist, from: 0, seconds: 1)?.0, .declined)
    }

    func testAPalmAlreadyOpenWhenTheQuestionArrivesMustBeLetGoOfFirst() {
        var g = ConfirmGesture()
        g.begin(currentPose: .palm)
        XCTAssertNil(run(&g, .palm, from: 0, seconds: 3), "the palm that clicked a moment ago is not an answer")
        XCTAssertNil(run(&g, .fist, from: 3, seconds: 0.2))
        let result = run(&g, .palm, from: 3.2, seconds: 1)
        XCTAssertEqual(result?.0, .confirmed)
    }

    func testOtherPosesAndNoHandNeverAnswer() {
        var g = ConfirmGesture()
        g.begin(currentPose: nil)
        for pose in [Pose.point, .pinch, .twoFingers, .other] { XCTAssertNil(run(&g, pose, from: 0, seconds: 2)) }
        XCTAssertNil(run(&g, nil, from: 2, seconds: 2))
        XCTAssertTrue(g.isWaiting)
    }

    func testOneMisreadFrameIsBridgedButALongGapRestartsTheHold() {
        var g = ConfirmGesture()
        g.begin(currentPose: nil)
        XCTAssertNil(run(&g, .palm, from: 0, seconds: 0.4))
        XCTAssertNil(g.update(pose: .other, at: 0.43))
        XCTAssertEqual(run(&g, .palm, from: 0.46, seconds: 0.5)?.0, .confirmed)

        var slow = ConfirmGesture()
        slow.begin(currentPose: nil)
        XCTAssertNil(run(&slow, .palm, from: 0, seconds: 0.4))
        XCTAssertNil(run(&slow, nil, from: 0.4, seconds: 0.5))
        XCTAssertNil(run(&slow, .palm, from: 0.9, seconds: 0.5), "the hold starts over after the hand left")
    }

    func testTimeScaleLengthensTheHold() {
        var g = ConfirmGesture(timeScale: 2)
        g.begin(currentPose: nil)
        XCTAssertNil(run(&g, .palm, from: 0, seconds: 1.1))
        XCTAssertEqual(run(&g, .palm, from: 1.1, seconds: 0.5)?.0, .confirmed)
    }

    func testProgressRisesWhileHeld() {
        var g = ConfirmGesture()
        g.begin(currentPose: nil)
        for t in stride(from: 0.0, through: 0.3, by: 0.1) { _ = g.update(pose: .palm, at: t) }
        XCTAssertEqual(g.progress(at: 0.3), 0.5, accuracy: 0.01)
    }
}
