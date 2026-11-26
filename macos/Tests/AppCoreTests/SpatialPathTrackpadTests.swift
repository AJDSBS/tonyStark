import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Simulation
import Spatial
import SpatialSimulation

/// The air trackpad on the app path: a calibrated session of a person on a sofa in front of a 65-inch television, who is first near
/// enough to point along a ray and then sits far back, where the spatial pointer hands them an air trackpad, and then comes close
/// again. Everything goes through `AppComposition` and `AppSession` with simulated sensors.
final class SpatialPathTrackpadTests: XCTestCase {
    private let tv: UInt32 = 31

    func testFarUserGetsTheAirTrackpadReachesTargetsAndComesBackToTheRayWithoutAJump() throws {
        let rig = SpatialRig(scene: SceneLibrary.tvSofa, builtInCamera: false)
        var room = SpatialRoom(scene: rig.scene, seed: 31)
        room.calibrate(rig)
        XCTAssertTrue(rig.session.isSpatialActive)
        let resolver = try XCTUnwrap(rig.session.resolver)

        var nearErrors: [Double] = []
        for (s, t) in [(0.25, 0.3), (0.75, 0.35), (0.5, 0.6), (0.3, 0.8)] {
            let target = SpatialTarget(display: tv, s: s, t: t)
            guard let cursor = room.point(at: target, rig: rig, hold: 0.9) else { XCTFail("no cursor near the screen at \(s), \(t)"); continue }
            nearErrors.append(distance(cursor, room.desktopPoint(target)))
        }
        print("spatial-path near ray error (points, 1920-wide tv): \(nearErrors.map { Int($0) }), mode \(String(describing: resolver.mode))")
        XCTAssertEqual(resolver.mode, .ray, "a person 1.1 m from a 65-inch television should point along a ray")
        XCTAssertLessThan(nearErrors.max() ?? .infinity, 120)

        room.run(3, rig: rig, pose: nil, headTo: HeadPose(midpoint: Vec3(150, 350, 2700), pitch: -0.05))
        room.run(1.0, rig: rig, pose: .point, at: SpatialTarget(display: tv, s: 0.5, t: 0.5))
        XCTAssertEqual(resolver.mode, .trackpad, "2.7 m from the screen the pointer should hand over to the air trackpad")
        XCTAssertEqual(rig.session.isSpatialActive, true)

        room.handFromEye = room.lineTip(toward: room.aim!) - room.eye
        var held: [Double] = []
        for (s, t) in [(0.75, 0.3), (0.2, 0.25), (0.3, 0.8), (0.8, 0.75)] {
            let result = room.steer(toward: room.desktopPoint(SpatialTarget(display: tv, s: s, t: t)), rig: rig, timeout: 5)
            print("spatial-path trackpad target (\(s), \(t)): acquired \(result.acquired.map { String(format: "%.2f s", $0) } ?? "never"), mean hold error \(Int(result.held.reduce(0, +) / Double(max(1, result.held.count)))) points")
            XCTAssertNotNil(result.acquired, "the trackpad cursor never got within a degree of (\(s), \(t))")
            XCTAssertLessThan(result.acquired ?? .infinity, 3)
            held += result.held
        }
        let meanHeld = held.reduce(0, +) / Double(max(1, held.count))
        XCTAssertFalse(held.isEmpty)
        XCTAssertLessThan(held.max() ?? .infinity, 250, "the trackpad cursor wandered from the target while the user held it")
        XCTAssertLessThan(meanHeld, 80)

        var samples: [SpatialSample] = []
        var offsets: [(time: Double, points: Double)] = []
        room.run(4, rig: rig, pose: .point, headTo: rig.scene.seat) { moment in
            samples.append(moment.sample(rig))
            offsets.append((moment.time, resolver.pointer.handoffOffset))
        }
        let change = try XCTUnwrap(zip(samples, samples.dropFirst()).first { $0.mode == .trackpad && $1.mode == .ray }?.1.time,
                                   "the pointer never went back to the ray when the user came close again")
        let before = max(largestStep(samples, from: change - 0.3, length: 0.3, of: \.cursor), 1)
        let jumpCursor = largestStep(samples, from: change, length: 0.5, of: \.cursor)
        let jumpOutput = largestStep(samples, from: change, length: 0.5, of: \.output)
        let unhandled = offsets.first { $0.time >= change }?.points ?? 0
        print("spatial-path trackpad hold error mean \(Int(meanHeld)) max \(Int(held.max() ?? 0)) points; switch back to ray: largest step in 0.5 s after the change \(Int(jumpCursor)) points on the cursor, \(Int(jumpOutput)) on the pointer's output (\(Int(before)) before), a jump of \(Int(unhandled)) points absorbed by the handoff")
        XCTAssertGreaterThan(unhandled, 200, "the two pointing models should disagree enough for the handoff to matter")
        XCTAssertLessThan(jumpCursor, 150, "the cursor jumped when the pointer went from the trackpad back to the ray")
        XCTAssertLessThan(jumpOutput, 150)

        room.handFromEye = nil
        room.run(0.5, rig: rig, pose: nil)
        var backErrors: [Double] = []
        for (s, t) in [(0.3, 0.3), (0.7, 0.7)] {
            let target = SpatialTarget(display: tv, s: s, t: t)
            guard let cursor = room.point(at: target, rig: rig, settle: 1.2, hold: 0.8) else { XCTFail("no cursor after coming back"); continue }
            backErrors.append(distance(cursor, room.desktopPoint(target)))
        }
        print("spatial-path ray error after coming back (points): \(backErrors.map { Int($0) })")
        XCTAssertEqual(resolver.mode, .ray)
        XCTAssertLessThan(backErrors.max() ?? .infinity, 120)
    }
}
