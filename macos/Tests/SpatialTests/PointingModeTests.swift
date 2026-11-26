import XCTest
@testable import Spatial

final class PointingModeTests: XCTestCase {
    func testDistanceSwitchWaitsAndHasHysteresis() {
        var mode = DistanceModeSwitch()
        var t = 0.0
        func feed(_ farness: Double, for seconds: Double) -> Bool {
            var relative = mode.relative
            let end = t + seconds
            while t < end { relative = mode.update(farness: farness, at: t); t += 1.0 / 30 }
            return relative
        }
        XCTAssertFalse(feed(1.2, for: 0.2), "too brief to switch")
        XCTAssertFalse(feed(0.95, for: 2))
        XCTAssertTrue(feed(1.1, for: 0.5))
        XCTAssertTrue(feed(0.9, for: 3), "between the exit and entry thresholds it stays put")
        XCTAssertFalse(feed(0.7, for: 0.5))
    }

    func testFlickeringFarnessNeverFlipsTheMode() {
        var mode = DistanceModeSwitch()
        var changes = 0, last = false
        for i in 0..<600 {
            let relative = mode.update(farness: i % 6 < 3 ? 1.05 : 0.95, at: Double(i) / 30)
            if relative != last { changes += 1; last = relative }
        }
        XCTAssertEqual(changes, 0)
    }

    func testFarnessCountsDistanceAndScreenAngle() {
        let mode = DistanceModeSwitch()
        XCTAssertEqual(mode.farness(eyeDistanceMM: 3000, angularWidthDegrees: 40), 2, accuracy: 1e-9)
        XCTAssertEqual(mode.farness(eyeDistanceMM: 600, angularWidthDegrees: 5), 2, accuracy: 1e-9)
        XCTAssertLessThan(mode.farness(eyeDistanceMM: 600, angularWidthDegrees: 30), 1)
    }

    func testHandoffStartsWhereTheCursorIsAndAbsorbsTheOffset() {
        var handoff = Handoff()
        handoff.begin(displayed: (500, 400), model: (700, 400), holding: false, at: 0)
        let first = handoff.apply((700, 400), at: 0)
        XCTAssertEqual(first.x, 500, accuracy: 1e-9, "no visible jump at the change")
        var previous = first
        var x = 700.0, largestStep = 0.0
        for i in 1...90 {
            x += 4
            let shown = handoff.apply((x, 400), at: Double(i) / 30)
            largestStep = max(largestStep, abs(shown.x - previous.x))
            previous = shown
        }
        XCTAssertEqual(handoff.magnitude, 0, accuracy: 0.5)
        XCTAssertLessThan(largestStep, 30)
    }

    func testHoldingKeepsTheOffsetUntilReleased() {
        var handoff = Handoff()
        handoff.begin(displayed: (100, 100), model: (160, 100), holding: true, at: 0)
        for i in 1...30 { _ = handoff.apply((160 + Double(i) * 5, 100), at: Double(i) / 30) }
        XCTAssertEqual(handoff.magnitude, 60, accuracy: 1e-9)
        handoff.release()
        for i in 31...150 { _ = handoff.apply((160 + Double(i) * 5, 100), at: Double(i) / 30) }
        XCTAssertLessThan(handoff.magnitude, 1)
    }

    func testViewingAngleScaleIsOneAtTheReferenceAndGrowsWithDistance() {
        var sizing = ViewingAngleSizing()
        let c = ViewingAngleSizing.Configuration.standard
        XCTAssertEqual(sizing.idealScale(distanceMM: c.referenceDistanceMM, millimetresPerPoint: c.referenceMillimetresPerPoint), 1, accuracy: 1e-9)
        let tv = sizing.idealScale(distanceMM: 2500, millimetresPerPoint: 1439 / 1920.0)
        XCTAssertEqual(tv, (2500 / 550) * (0.195 / (1439 / 1920.0)), accuracy: 1e-9)
        let ref = ViewingAngleSizing.degrees(points: 100, distanceMM: 550, millimetresPerPoint: 0.195)
        XCTAssertEqual(ViewingAngleSizing.degrees(points: 100 * tv, distanceMM: 2500, millimetresPerPoint: 1439 / 1920.0), ref, accuracy: 0.01)
        XCTAssertEqual(ViewingAngleSizing.points(degrees: ref, distanceMM: 550, millimetresPerPoint: 0.195), 100, accuracy: 1e-6)
        XCTAssertEqual(sizing.update(distanceMM: 200, millimetresPerPoint: 0.3, at: 0), c.minimumScale, accuracy: 1e-9)
        XCTAssertTrue(sizing.clamped, "text never drops below the legible minimum")
    }

    func testViewingAngleSizingIgnoresJitterAndHoldsWithoutADistance() {
        var sizing = ViewingAngleSizing()
        let start = sizing.update(distanceMM: 1100, millimetresPerPoint: 0.195, at: 0)
        var t = 0.0
        for i in 0..<60 { t = Double(i + 1) / 30; _ = sizing.update(distanceMM: 1100 * (i % 2 == 0 ? 1.01 : 0.99), millimetresPerPoint: 0.195, at: t) }
        XCTAssertEqual(sizing.scale, start, accuracy: 1e-9)
        XCTAssertEqual(sizing.update(distanceMM: nil, millimetresPerPoint: 0.195, at: t + 1), start, accuracy: 1e-9)
        for i in 0..<120 { _ = sizing.update(distanceMM: 2200, millimetresPerPoint: 0.195, at: t + 1 + Double(i) / 30) }
        XCTAssertEqual(sizing.scale, 4, accuracy: 0.3)
    }

    func testRecalibrationMonitorNeedsThreeSpotChecks() {
        var monitor = RecalibrationMonitor()
        monitor.recordSpotCheck(residualDegrees: 19)
        monitor.recordSpotCheck(residualDegrees: 1)
        XCTAssertFalse(monitor.needsRecalibration, "one bad check far from the calibration seat is not drift")
        monitor.recordSpotCheck(residualDegrees: 0.8)
        XCTAssertFalse(monitor.needsRecalibration)
        monitor.recordSpotCheck(residualDegrees: 3.2)
        monitor.recordSpotCheck(residualDegrees: 3.5)
        XCTAssertFalse(monitor.needsRecalibration, "a few degrees is spot-check noise, not a reason to nag")
        monitor.recordSpotCheck(residualDegrees: 6.2)
        monitor.recordSpotCheck(residualDegrees: 6.5)
        XCTAssertEqual(monitor.reason, .spotCheckDrift(degrees: 6.2))
        monitor.reset()
        XCTAssertFalse(monitor.needsRecalibration)
    }

    func testRecalibrationMonitorNoticesMissedScreensAndAChangedFace() {
        var monitor = RecalibrationMonitor()
        for i in 0..<150 { monitor.recordPointing(onScreen: i % 5 == 0, at: Double(i) / 30) }
        guard case .raysMissScreens = monitor.reason else { return XCTFail("rays beside every screen for five seconds") }
        var face = RecalibrationMonitor()
        face.recordInterocular(currentMM: 63.5, calibratedMM: 63)
        XCTAssertFalse(face.needsRecalibration)
        face.recordInterocular(currentMM: 58, calibratedMM: 63)
        XCTAssertTrue(face.needsRecalibration)
    }
}
