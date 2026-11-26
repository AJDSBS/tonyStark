import XCTest
import Gestures
import Perception
@testable import Onboarding

final class OnboardingControllerTests: XCTestCase {
    private let display = DisplayGeometry(widthPoints: 1440, heightPoints: 900, widthMM: 286, heightMM: 179)

    private func pointing(extra: Double = 0) -> PoseFeatures {
        PoseFeatures(reach: [1.9 + extra, 0.9, 0.9, 0.9], straight: [true, false, false, false], thumbIndex: 1.2, thumbMiddle: 1.2, tipsLifted: true)
    }

    /// Feeds `seconds` of frames at 30 fps with the hand at `aim`.
    private func hold(_ c: OnboardingController, _ f: PoseFeatures, at aim: Point, from t: Double, for seconds: Double) -> Double {
        var time = t
        while time < t + seconds {
            c.update(OnboardingInput(time: time, features: f, aim: aim))
            time += 1.0 / 30
        }
        return time
    }

    func testWaitsForTheCameraThenForAPointingHand() {
        let c = OnboardingController(display: display, now: 0)
        XCTAssertEqual(c.step, .camera)
        _ = hold(c, pointing(), at: Point(0.5, 0.5), from: 0, for: 1)
        XCTAssertEqual(c.step, .camera, "frames alone do not start setup before the camera is ready")
        c.cameraReady(at: 1)
        XCTAssertEqual(c.step, .showHand)
        _ = hold(c, pointing(), at: Point(0.5, 0.5), from: 1, for: 0.6)
        XCTAssertEqual(c.step, .calibrate(0))
    }

    func testAFistDoesNotCountAsAPointingHand() {
        let c = OnboardingController(display: display, now: 0)
        c.cameraReady(at: 0)
        let fist = PoseFeatures(reach: [0.8, 0.8, 0.8, 0.8], straight: [false, false, false, false], thumbIndex: 1, thumbMiddle: 1, tipsLifted: false)
        _ = hold(c, fist, at: Point(0.5, 0.5), from: 0, for: 2)
        XCTAssertEqual(c.step, .showHand)
    }

    func testEachTargetCapturesItselfOnceTheHandIsStill() {
        let c = OnboardingController(display: display, now: 0)
        c.cameraReady(at: 0)
        var t = hold(c, pointing(), at: Point(0.5, 0.5), from: 0, for: 0.6)
        XCTAssertEqual(c.step, .calibrate(0))
        // A moving hand captures nothing.
        for i in 0..<30 { c.update(OnboardingInput(time: t, features: pointing(), aim: Point(0.2 + Double(i) * 0.01, 0.3))); t += 1.0 / 30 }
        XCTAssertEqual(c.step, .calibrate(0))
        t = hold(c, pointing(), at: Point(0.4, 0.4), from: t, for: 1)
        XCTAssertEqual(c.step, .calibrate(1))
        // Staying where the last capture was does not capture the next target.
        t = hold(c, pointing(), at: Point(0.4, 0.4), from: t, for: 2)
        XCTAssertEqual(c.step, .calibrate(1))
    }

    func testFiveTargetsThenEnrollmentThenPracticeThenPermissions() {
        let c = OnboardingController(display: display, now: 0)
        c.cameraReady(at: 0)
        var t = hold(c, pointing(), at: Point(0.5, 0.5), from: 0, for: 0.6)
        for corner in [Point(0.4, 0.4), Point(0.6, 0.4), Point(0.6, 0.6), Point(0.4, 0.6), Point(0.5, 0.5)] {
            t = hold(c, pointing(), at: corner, from: t + 0.1, for: 1.1)
        }
        XCTAssertEqual(c.step, .enroll(.palm))
        XCTAssertNotNil(c.calibration)
        let palm = PoseFeatures(reach: [2, 2, 1.9, 1.7], straight: [true, true, true, true], thumbIndex: 1.5, thumbMiddle: 1.5, tipsLifted: true)
        t = hold(c, palm, at: Point(0.5, 0.5), from: t, for: 1.5)
        XCTAssertEqual(c.step, .enroll(.fist))
        let fist = PoseFeatures(reach: [0.8, 0.8, 0.8, 0.8], straight: [false, false, false, false], thumbIndex: 1, thumbMiddle: 1, tipsLifted: false)
        t = hold(c, fist, at: Point(0.5, 0.5), from: t, for: 1.5)
        XCTAssertEqual(c.step, .enroll(.pinch))
        let pinch = PoseFeatures(reach: [1.4, 1.4, 0.9, 0.9], straight: [true, true, false, false], thumbIndex: 0.3, thumbMiddle: 0.3, tipsLifted: true)
        t = hold(c, pinch, at: Point(0.5, 0.5), from: t, for: 1.5)
        XCTAssertEqual(c.step, .practice)
        c.practiceClicked(at: t)
        XCTAssertEqual(c.step, .permissions)
        c.permissionsGranted(at: t + 5)
        XCTAssertTrue(c.isFinished)
        XCTAssertEqual(c.elapsed, t + 5, accuracy: 1e-9)
    }

    func testEnrollmentRejectsTheWrongPoseAndKeepsWaiting() {
        let c = OnboardingController(display: display, now: 0)
        c.cameraReady(at: 0)
        var t = hold(c, pointing(), at: Point(0.5, 0.5), from: 0, for: 0.6)
        for corner in [Point(0.4, 0.4), Point(0.6, 0.4), Point(0.6, 0.6), Point(0.4, 0.6), Point(0.5, 0.5)] {
            t = hold(c, pointing(), at: corner, from: t + 0.1, for: 1.1)
        }
        XCTAssertEqual(c.step, .enroll(.palm))
        // Still pointing when asked for a palm.
        t = hold(c, pointing(), at: Point(0.5, 0.5), from: t, for: 7)
        XCTAssertEqual(c.step, .enroll(.palm))
        XCTAssertFalse(c.hints.isEmpty, "waiting too long produces a hint")
    }

    func testGrantingPermissionEarlyDoesNotSkipSteps() {
        let c = OnboardingController(display: display, now: 0)
        c.permissionsGranted(at: 1)
        XCTAssertEqual(c.step, .camera)
    }

    func testPracticeCanBeSkipped() {
        let c = OnboardingController(display: display, now: 0)
        c.skipPractice(at: 1)
        XCTAssertFalse(c.skippedPractice, "only effective during practice")
    }
}
