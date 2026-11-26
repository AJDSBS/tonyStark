import XCTest
import Perception
import Spatial
import Simulation
@testable import SpatialSimulation

final class SpatialSimulationTests: XCTestCase {
    func p50(_ r: SpatialRunResult) -> Double { LinearAlgebra.median(r.holds.map(\.errorDegrees)) ?? .infinity }

    /// With no tracker error, no aiming error and no sway, what is left is the model: it should almost vanish, on the
    /// scene that once exposed the off-axis eye-depth bias.
    func testNoiseFreeDeskRecoversThePointing() {
        for index in 0..<2 {
            let r = SpatialRunner.run(SceneLibrary.desk, seed: SpatialRunner.seed(scene: SceneLibrary.desk.name, index: index), noise: .none)
            XCTAssertTrue(r.calibrated, r.calibrationFailure ?? "")
            XCTAssertLessThan(p50(r), 0.4)
            XCTAssertLessThan(LinearAlgebra.quantile(r.holds.map(\.errorDegrees), 0.95) ?? .infinity, 1.5)
            XCTAssertFalse(r.recalibrationFlagged)
        }
    }

    func testRunsAreReproducibleBySeed() {
        let scene = SceneLibrary.laptop13
        let a = SpatialRunner.run(scene, seed: 42), b = SpatialRunner.run(scene, seed: 42), c = SpatialRunner.run(scene, seed: 43)
        XCTAssertEqual(a.holds.map(\.errorDegrees), b.holds.map(\.errorDegrees))
        XCTAssertNotEqual(a.holds.map(\.errorDegrees), c.holds.map(\.errorDegrees))
    }

    func testRayPointingBeatsTheFourPointMappingAfterTheChairMoves() {
        for index in 0..<3 {
            let r = SpatialRunner.run(SceneLibrary.laptop13, seed: SpatialRunner.seed(scene: SceneLibrary.laptop13.name, index: index))
            let moved = r.holds.filter(\.afterMove)
            let ray = LinearAlgebra.median(moved.map(\.errorDegrees)) ?? .infinity
            let phase0 = LinearAlgebra.median(moved.compactMap(\.baselineDegrees)) ?? 0
            XCTAssertLessThan(ray, 1.2)
            XCTAssertGreaterThan(phase0, 3 * ray)
            XCTAssertEqual(r.modeChanges, 0)
        }
    }

    func testFarScreensSwitchToTheTrackpadAndBack() {
        for index in 0..<3 {
            let r = SpatialRunner.run(SceneLibrary.tvSofa, seed: SpatialRunner.seed(scene: SceneLibrary.tvSofa.name, index: index))
            XCTAssertTrue(r.calibrated, r.calibrationFailure ?? "")
            XCTAssertTrue(r.expectedModeChanges.contains(r.modeChanges), "\(r.modeChanges) mode changes")
        }
    }

    /// Given the true distance, the HUD subtends its design angle from 10 to 120 inches. The only exceptions are pairs at the
    /// legibility floor, where the HUD stays larger than designed and never smaller.
    func testHUDSizingMathHoldsTheDesignAngle() {
        let sweep = SpatialBench.hudSizingSweep()
        XCTAssertEqual(sweep.count, 60)
        for pair in sweep where pair.clamp == nil { XCTAssertLessThan(abs(pair.errorPercent), 10, "\(pair.name) at \(pair.distanceMM) mm") }
        for pair in sweep where pair.clamp != nil {
            XCTAssertLessThan(pair.idealScale, ViewingAngleSizing.Configuration.standard.minimumScale, pair.name)
            XCTAssertGreaterThanOrEqual(pair.errorPercent, -0.5, pair.name)
        }
    }

    /// From across the room the projector is on the air trackpad, and the simulated user can steer onto targets with it.
    func testProjectorTrackpadReachesTargets() {
        let scene = SceneLibrary.projector
        let r = SpatialRunner.run(scene, seed: SpatialRunner.seed(scene: scene.name, index: 0))
        XCTAssertFalse(r.trackpadErrors.isEmpty)
        XCTAssertLessThan(LinearAlgebra.median(r.trackpadErrors) ?? .infinity, 1.5)
        XCTAssertGreaterThan(r.trackpadAcquisition.compactMap { $0 }.count, r.trackpadAcquisition.count / 2)
    }

    func testThrottledFaceTrackingLeavesHandLatencyAlone() {
        for profile in ThrottleProfile.standard {
            let none = ThrottleBench.run(.none, profile: profile, seconds: 20, seed: 1)
            let throttled = ThrottleBench.run(.throttled, profile: profile, seconds: 20, seed: 1)
            let naive = ThrottleBench.run(.everyFrameBeforeDelivery, profile: profile, seconds: 20, seed: 1)
            func q(_ r: ThrottleResult, _ p: Double) -> Double { LinearAlgebra.quantile(r.latencies, p) ?? .infinity }
            XCTAssertLessThan(q(throttled, 0.5) - q(none, 0.5), 2, profile.name)
            XCTAssertLessThan(q(throttled, 0.95) - q(none, 0.95), 7, profile.name)
            XCTAssertGreaterThan(q(naive, 0.95) - q(none, 0.95), q(throttled, 0.95) - q(none, 0.95), profile.name)
            XCTAssertGreaterThanOrEqual(throttled.faceRate, 9, profile.name)
        }
    }

    /// The face estimator on simulated landmarks with no noise: within a few percent of the true depth once it has
    /// learned the eye spacing, for a frontal head and for one turned toward a side monitor.
    func testFaceDepthOnSimulatedLandmarks() throws {
        var random = SeededRandom(seed: 9)
        var user = TrueUser.random(&random)
        user.irisMM = 11.7; user.glasses = 1
        var sensor = Sensor(trueIntrinsics: .assumed(width: 640, height: 480), face: SpatialNoise.none.face, hand: .none, random: SeededRandom(seed: 3))
        var estimator = FaceGeometryEstimator(intrinsics: .assumed(width: 640, height: 480))
        for i in 0..<90 {
            let face = try XCTUnwrap(sensor.observeFace(head: HeadPose(midpoint: Vec3(0, -100, 600)), user: user, dt: 1.0 / 12))
            _ = estimator.estimate(face, at: Double(i) / 12)
        }
        XCTAssertEqual(try XCTUnwrap(estimator.interocularMM), user.interocularMM, accuracy: user.interocularMM * 0.02)
        for (midpoint, yaw) in [(Vec3(0, -100, 600), 0.0), (Vec3(-150, -130, 600), 0.45)] {
            let face = try XCTUnwrap(sensor.observeFace(head: HeadPose(midpoint: midpoint, yaw: yaw), user: user, dt: 1.0 / 12))
            let e = try XCTUnwrap(estimator.estimate(face, at: 10))
            let eye = (Vec3(e.leftEye) + Vec3(e.rightEye)) / 2
            XCTAssertLessThan(eye.distance(to: midpoint), 0.02 * midpoint.length, "yaw \(yaw)")
        }
    }
}
