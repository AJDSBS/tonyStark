import XCTest
@testable import Gestures
import Perception

final class LightingTests: XCTestCase {
    func testAUniformMidGrayFrameIsGoodLight() throws {
        let stats = try XCTUnwrap(LumaAnalyzer.analyze(width: 320, height: 240) { _, _ in 0.5 })
        XCTAssertEqual(stats.meanLuma, 0.5, accuracy: 1e-9)
        XCTAssertEqual(LightingMonitor.classify(stats), .good)
    }

    func testADarkFrameIsDim() throws {
        let stats = try XCTUnwrap(LumaAnalyzer.analyze(width: 320, height: 240) { _, _ in 0.06 })
        XCTAssertEqual(LightingMonitor.classify(stats), .dim)
    }

    func testABrightWindowBehindADarkHandIsBacklit() throws {
        let stats = try XCTUnwrap(LumaAnalyzer.analyze(width: 320, height: 240, roi: (x0: 0.35, y0: 0, x1: 0.65, y1: 1)) { x, _ in
            (112...208).contains(x) ? 0.15 : 0.8
        })
        XCTAssertEqual(LightingMonitor.classify(stats), .backlit)
    }

    func testHorizontalStripesAreFlicker() throws {
        let stats = try XCTUnwrap(LumaAnalyzer.analyze(width: 320, height: 240) { _, y in (y / 6) % 2 == 0 ? 0.35 : 0.6 })
        XCTAssertEqual(LightingMonitor.classify(stats), .flickering)
    }

    func testASteadyGradientIsNotFlicker() throws {
        let stats = try XCTUnwrap(LumaAnalyzer.analyze(width: 320, height: 240) { _, y in 0.3 + 0.3 * Double(y) / 240 })
        XCTAssertEqual(LightingMonitor.classify(stats), .good)
    }

    func testAFrameTooSmallToSampleGivesNoStatistics() {
        XCTAssertNil(LumaAnalyzer.analyze(width: 16, height: 16) { _, _ in 0.5 })
    }

    func testTheFirstReadingIsTrustedAndLaterChangesNeedAboutASecond() {
        var monitor = LightingMonitor()
        monitor.update(LightStats(meanLuma: 0.05), at: 0)
        XCTAssertEqual(monitor.assessment.quality, .dim)
        XCTAssertNotNil(monitor.assessment.advice)
        monitor.update(LightStats(meanLuma: 0.5), at: 0.5)
        XCTAssertEqual(monitor.assessment.quality, .dim, "one bright moment does not change the verdict")
        for i in 1...40 { monitor.update(LightStats(meanLuma: 0.5), at: 0.5 + Double(i) * 0.04) }
        XCTAssertEqual(monitor.assessment.quality, .good)
        XCTAssertEqual(monitor.assessment.poseHold, 0)
    }

    func testPoorLightAsksForPatienceAndGoodLightDoesNot() {
        var monitor = LightingMonitor()
        monitor.update(LightStats(meanLuma: 0.08), at: 0)
        XCTAssertGreaterThan(monitor.assessment.poseHold, 0)
        XCTAssertGreaterThan(monitor.assessment.gapFill, 0)
        XCTAssertEqual(LightingAssessment.unknown.poseHold, 0)
    }
}

final class InteractionProfileTests: XCTestCase {
    func testTheLegacyProfileIsTheEngineBeforeProfilesExisted() {
        let legacy = InteractionProfile.legacy
        XCTAssertEqual(legacy.gestureOptions.extraShortcuts, true)
        XCTAssertNil(legacy.gestureOptions.armStillness)
        XCTAssertEqual(legacy.accessibility.stabilization, .off)
        XCTAssertFalse(legacy.adaptsToUser); XCTAssertFalse(legacy.compensatesLighting)
    }

    func testTheStandardProfileHasOneGesturePerCommandAndMustSeeAHeldPoint() {
        let options = InteractionProfile.standard.gestureOptions
        XCTAssertFalse(options.extraShortcuts)
        XCTAssertNotNil(options.armStillness)
    }

    func testOneHandedAndTimeScaleReachTheGestureOptions() {
        let profile = InteractionProfile(accessibility: AccessibilityOptions(timeScale: 2, oneHanded: true))
        XCTAssertEqual(profile.gestureOptions.timeScale, 2)
        XCTAssertTrue(profile.gestureOptions.oneHanded)
    }

    func testProfilesSurviveEncoding() throws {
        var profile = InteractionProfile.standard
        profile.accessibility = AccessibilityOptions(stabilization: .strong, timeScale: 1.5, dwellClick: DwellConfig(seconds: 1.2), reduceMotion: true, largeTarget: true, announce: true)
        let decoded = try JSONDecoder().decode(InteractionProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded, profile)
    }

    func testATremorTurnsTheFilterIntoAGentleLowPassAndNoTremorLeavesItAlone() {
        let base = CursorSmoothingConfig.standard
        let calm = base.adapted(gain: CursorSmoothingConfig.referenceGain, tremor: 0, reduceMotion: false)
        XCTAssertEqual(calm, base)
        let shaky = base.adapted(gain: CursorSmoothingConfig.referenceGain, tremor: 1, reduceMotion: false)
        XCTAssertEqual(shaky.filter.beta, 0, accuracy: 1e-12, "a shake must not open the filter by looking fast")
        XCTAssertGreaterThan(shaky.filter.minCutoff, 0.7); XCTAssertLessThan(shaky.filter.minCutoff, 1.6)
    }

    func testReduceMotionTurnsPredictionOff() {
        XCTAssertFalse(CursorSmoothingConfig.standard.adapted(gain: 1, tremor: 0, reduceMotion: true).prediction.enabled)
        XCTAssertTrue(CursorSmoothingConfig.standard.adapted(gain: 1, tremor: 0, reduceMotion: false).prediction.enabled)
    }

    func testALargeGainLowersTheRestingCutoffButNotBelowAFloorAndKeepsTheDeadSpeed() {
        let base = CursorSmoothingConfig.standard
        let high = base.adapted(gain: 6, tremor: 0, reduceMotion: false)
        XCTAssertLessThan(high.filter.minCutoff, base.filter.minCutoff)
        XCTAssertGreaterThanOrEqual(high.filter.minCutoff, base.filter.minCutoff * 0.7 - 1e-12)
        XCTAssertEqual(high.filter.deadSpeed, base.filter.deadSpeed)
    }
}

final class ArmingStillnessTests: XCTestCase {
    private func point(_ x: Double) -> HandSample { HandSample(pose: .point, aim: Point(x, 0.4), anchor: Point(x, 0.6)) }

    func testAHeldPointArmsTheCursor() {
        var machine = GestureMachine(options: .unified)
        var armed = false
        for i in 0...25 where machine.update(point(0.5 + 0.004 * sin(Double(i))), at: Double(i) * 0.04).contains(.armed) { armed = true }
        XCTAssertTrue(armed)
    }

    func testAWavingHandWithAFingerUpDoesNotArm() {
        var unified = GestureOptions.unified; unified.armStillness = 0.05
        var machine = GestureMachine(options: unified)
        var armed = false
        for i in 0...50 where machine.update(point(0.3 + 0.4 * Double(i % 20) / 20), at: Double(i) * 0.04).contains(.armed) { armed = true }
        XCTAssertFalse(armed)
    }

    func testTheOlderGrammarArmsWhereverTheHandIs() {
        var machine = GestureMachine(options: .extended)
        var armed = false
        for i in 0...50 where machine.update(point(0.3 + 0.4 * Double(i % 20) / 20), at: Double(i) * 0.04).contains(.armed) { armed = true }
        XCTAssertTrue(armed)
    }
}
