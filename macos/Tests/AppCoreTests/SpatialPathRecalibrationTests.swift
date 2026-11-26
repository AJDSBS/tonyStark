import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Simulation
import Spatial
import SpatialSimulation

/// What the app does when the room no longer matches the calibration, and how well it knows when it does: the recalibration
/// monitor on the resolver, the hint `AppSession` shows, and the one-target aim check. Every sensor is simulated and seeded.
final class SpatialPathRecalibrationTests: XCTestCase {
    private let targets = [(0.2, 0.3), (0.8, 0.3), (0.5, 0.55), (0.3, 0.8), (0.75, 0.75), (0.5, 0.2), (0.15, 0.6), (0.85, 0.55)]
    private let monitors: [UInt32] = [11, 12, 13]

    /// Points at a round of targets spread over `displays` and, after each of the first `checks` rounds, takes an aim check at the
    /// centre of the first display. Returns the residuals the checks reported, in degrees.
    private func use(_ room: inout SpatialRoom, _ rig: SpatialRig, displays: [UInt32], rounds: Int, checks: Int) -> [Double] {
        var residuals: [Double] = []
        for round in 0..<rounds {
            for (index, (s, t)) in targets.enumerated() {
                _ = room.point(at: SpatialTarget(display: displays[index % displays.count], s: s, t: t), rig: rig, settle: 0.6, hold: 0.6)
                room.run(0.4, rig: rig, pose: nil)
            }
            guard round < checks else { continue }
            rig.session.beginAimCheck(displayID: displays[0]) { residuals.append($0) }
            _ = room.point(at: SpatialTarget(display: displays[0], s: 0.5, t: 0.5), rig: rig, settle: 0.6, hold: 1.5)
            room.run(0.4, rig: rig, pose: nil)
        }
        return residuals
    }

    private func format(_ values: [Double]) -> String { values.map { String(format: "%.2f", $0) }.joined(separator: ", ") }

    func testAnUnmovedRoomNeverRaisesTheRecalibrationHint() {
        for (scene, seed, displays, built) in [(SceneLibrary.laptop13, UInt64(41), [UInt32(1)], true), (SceneLibrary.cameraBump, 42, monitors, false)] {
            var (rig, room) = SpatialRig.calibrated(scene, seed: seed, builtInCamera: built)
            let residuals = use(&room, rig, displays: displays, rounds: 6, checks: 3)
            print("spatial-path unmoved \(scene.name): aim checks [\(format(residuals))] degrees over \(Int(room.time - StreamGenerator.epoch)) s, hint \(rig.session.recalibrationHint ?? "none")")
            XCTAssertEqual(residuals.count, 3, scene.name)
            XCTAssertNil(rig.session.recalibrationHint, scene.name)
            XCTAssertEqual(rig.recalibrationRaised, [], scene.name)
            XCTAssertNil(rig.session.resolver?.monitor.reason, scene.name)
        }
    }

    func testABumpedCameraRaisesTheHintExactlyOnceAndDismissingClearsIt() throws {
        var (rig, room) = SpatialRig.calibrated(SceneLibrary.cameraBump, seed: 43, builtInCamera: false)
        _ = use(&room, rig, displays: monitors, rounds: 1, checks: 1)
        XCTAssertNil(rig.session.recalibrationHint, "the hint appeared before anything moved")

        room.sensor.bump = Mat3.rotation(Vec3(0.25, 0.1, 0))
        var residuals = use(&room, rig, displays: [11, 12, 13], rounds: 3, checks: 3)
        print("spatial-path bumped camera: aim checks [\(format(residuals))] degrees, hint \"\(rig.session.recalibrationHint ?? "none")\"")
        XCTAssertGreaterThan(residuals.min() ?? 0, 5, "a camera knocked 15 degrees should show in every aim check")
        XCTAssertEqual(rig.recalibrationRaised.count, 1, "onRecalibrationNeeded should fire once, not on every frame or check")
        let hint = try XCTUnwrap(rig.session.recalibrationHint)
        XCTAssertEqual(rig.recalibrationRaised.first, hint)
        XCTAssertTrue(hint.contains("Aim checks are off by"), hint)
        guard case .spotCheckDrift? = rig.session.resolver?.monitor.reason else { return XCTFail("unexpected reason \(String(describing: rig.session.resolver?.monitor.reason))") }

        _ = use(&room, rig, displays: monitors, rounds: 2, checks: 0)
        XCTAssertEqual(rig.recalibrationRaised.count, 1, "more pointing in the same wrong room must not repeat the notice")
        XCTAssertEqual(rig.session.recalibrationHint, hint)

        rig.session.dismissRecalibrationHint()
        XCTAssertNil(rig.session.recalibrationHint)
        XCTAssertNil(rig.session.resolver?.monitor.reason)
        _ = use(&room, rig, displays: monitors, rounds: 2, checks: 0)
        XCTAssertNil(rig.session.recalibrationHint, "a dismissed hint should stay away until there is new evidence")
        XCTAssertEqual(rig.recalibrationRaised.count, 1)

        residuals = use(&room, rig, displays: monitors, rounds: 3, checks: 3)
        XCTAssertEqual(rig.recalibrationRaised.count, 2, "the room is still wrong, so fresh aim checks should raise it again")
        XCTAssertNotNil(rig.session.recalibrationHint)
    }

    func testAMovedMonitorRaisesTheHintExactlyOnce() throws {
        var (rig, room) = SpatialRig.calibrated(SceneLibrary.cameraBump, seed: 44, builtInCamera: false)
        room.scene.screens[0].plane.centre = room.scene.screens[0].plane.centre + Vec3(300, 0, 0)
        let residuals = use(&room, rig, displays: [11, 12, 13], rounds: 4, checks: 3)
        print("spatial-path monitor moved 300 mm: aim checks [\(format(residuals))] degrees, hint \"\(rig.session.recalibrationHint ?? "none")\"")
        XCTAssertGreaterThan(residuals.min() ?? 0, 5)
        XCTAssertEqual(rig.recalibrationRaised.count, 1)
        XCTAssertNotNil(rig.session.recalibrationHint)
        rig.session.dismissRecalibrationHint()
        XCTAssertNil(rig.session.recalibrationHint)
    }

    func testTheAimCheckReportsLessThanTwoDegreesInAGoodCalibration() {
        var worst = 0.0
        for (scene, seed, display, built) in [(SceneLibrary.laptop13, UInt64(21), UInt32(1), true), (SceneLibrary.laptop13, 22, 1, true), (SceneLibrary.laptop13, 23, 1, true),
                                              (SceneLibrary.cameraBump, 24, 11, false), (SceneLibrary.cameraBump, 25, 13, false)] {
            var (rig, room) = SpatialRig.calibrated(scene, seed: seed, builtInCamera: built)
            let calibration = rig.session.resolver?.model.residualDegrees ?? -1
            var reported: [Double] = []
            rig.session.beginAimCheck(displayID: display) { reported.append($0) }
            XCTAssertEqual(rig.session.resolver?.isSpotChecking, true)
            _ = room.point(at: SpatialTarget(display: display, s: 0.5, t: 0.5), rig: rig, settle: 0.6, hold: 1.5)
            print("spatial-path aim check \(scene.name) seed \(seed) display \(display): residual \(format(reported)) degrees (calibration fit \(String(format: "%.2f", calibration)))")
            XCTAssertEqual(reported.count, 1, "the aim check should report once")
            XCTAssertLessThan(reported.first ?? .infinity, 2)
            XCTAssertEqual(rig.session.resolver?.isSpotChecking, false)
            XCTAssertNil(rig.session.recalibrationHint)
            worst = max(worst, reported.first ?? .infinity)
        }
        XCTAssertLessThan(worst, 2)
    }
}
