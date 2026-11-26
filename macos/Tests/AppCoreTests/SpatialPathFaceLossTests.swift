import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Simulation
import Spatial
import SpatialSimulation

/// The face tracker losing the person while they point: the resolver drops to the four-point mapping of the display, and picks the
/// ray up again when the face returns, with the cursor handed over smoothly both ways.
final class SpatialPathFaceLossTests: XCTestCase {
    private func format(_ values: [Double]) -> String { values.map { String(Int($0)) }.joined(separator: ", ") }

    private struct Episode {
        var lostAt: Double
        var fellBackAt: Double?
        var returnedAt: Double
        var rayAgainAt: Double?
        var rayError: Double
        var fallbackError: Double
        var recoveredError: Double
        var lossStep: Double
        var recoveryStep: Double
        var lossOutputStep: Double
        var recoveryOutputStep: Double
        var offsetAtLoss: Double
        var offsetAtRecovery: Double
    }

    /// Points at `target` with the face tracked, loses the face for `hidden` seconds without the hand moving, then gets it back.
    private func episode(_ room: inout SpatialRoom, _ rig: SpatialRig, at target: SpatialTarget, hidden: Double) throws -> Episode {
        let resolver = try XCTUnwrap(rig.session.resolver)
        let goal = room.desktopPoint(target)
        room.faceVisible = true
        room.wobbleMM = 5
        let settled = try XCTUnwrap(room.point(at: target, rig: rig, settle: 1.0, hold: 1.0))
        XCTAssertEqual(resolver.mode, .ray)
        let rayError = distance(settled, goal)

        var samples: [SpatialSample] = []
        var offsets: [(time: Double, points: Double)] = []
        func record(_ moment: SpatialRoom) {
            samples.append(moment.sample(rig))
            offsets.append((moment.time, resolver.pointer.handoffOffset))
        }
        let lostAt = room.time
        room.faceVisible = false
        room.run(hidden, rig: rig, pose: .point, each: record)
        let fallbackError = rig.cursor(at: room.time).map { distance($0, goal) } ?? .infinity
        let finalMode = resolver.mode
        XCTAssertEqual(finalMode, .fallback, "with the face gone the pointer should be using the four-point mapping")

        let returnedAt = room.time
        room.faceVisible = true
        room.run(2.5, rig: rig, pose: .point, each: record)
        let recoveredError = rig.cursor(at: room.time).map { distance($0, goal) } ?? .infinity
        room.wobbleMM = 0

        let fellBackAt = zip(samples, samples.dropFirst()).first { $0.mode == .ray && $1.mode == .fallback }?.1.time
        let rayAgainAt = zip(samples, samples.dropFirst()).first { $0.mode == .fallback && $1.mode == .ray }?.1.time
        func offset(at time: Double?) -> Double { time.flatMap { t in offsets.first { $0.time >= t }?.points } ?? 0 }
        return Episode(lostAt: lostAt, fellBackAt: fellBackAt, returnedAt: returnedAt, rayAgainAt: rayAgainAt, rayError: rayError,
                       fallbackError: fallbackError, recoveredError: recoveredError,
                       lossStep: fellBackAt.map { largestStep(samples, from: $0, length: 0.5, of: \.cursor) } ?? .infinity,
                       recoveryStep: rayAgainAt.map { largestStep(samples, from: $0, length: 0.5, of: \.cursor) } ?? .infinity,
                       lossOutputStep: fellBackAt.map { largestStep(samples, from: $0, length: 0.5, of: \.output) } ?? .infinity,
                       recoveryOutputStep: rayAgainAt.map { largestStep(samples, from: $0, length: 0.5, of: \.output) } ?? .infinity,
                       offsetAtLoss: offset(at: fellBackAt), offsetAtRecovery: offset(at: rayAgainAt))
    }

    private func check(_ episode: Episode, _ label: String) {
        let delay = episode.fellBackAt.map { $0 - episode.lostAt }
        let back = episode.rayAgainAt.map { $0 - episode.returnedAt }
        print("spatial-path face lost (\(label)): ray error \(Int(episode.rayError)) points; fell back after \(delay.map { String(format: "%.2f", $0) } ?? "never") s, largest cursor step \(Int(episode.lossStep)) points (pointer output \(Int(episode.lossOutputStep)), offset to absorb \(Int(episode.offsetAtLoss))), fallback error \(Int(episode.fallbackError)) points; ray again after \(back.map { String(format: "%.2f", $0) } ?? "never") s, largest step \(Int(episode.recoveryStep)) (output \(Int(episode.recoveryOutputStep)), offset \(Int(episode.offsetAtRecovery))), error \(Int(episode.recoveredError)) points")
        XCTAssertNotNil(episode.fellBackAt, "\(label): the mode never changed when the face was lost")
        XCTAssertLessThan(delay ?? .infinity, 1.0, label)
        XCTAssertNotNil(episode.rayAgainAt, "\(label): the ray never came back when the face returned")
        XCTAssertLessThan(back ?? .infinity, 1.5, label)
        XCTAssertLessThan(episode.lossStep, 60, "\(label): the cursor jumped when the face was lost")
        XCTAssertLessThan(episode.lossOutputStep, 60, label)
        XCTAssertLessThan(episode.recoveryStep, 60, "\(label): the cursor jumped when the face returned")
        XCTAssertLessThan(episode.recoveryOutputStep, 60, label)
        XCTAssertLessThan(episode.fallbackError, 200, label)
        XCTAssertLessThan(episode.recoveredError, 100, label)
    }

    func testLosingTheFaceFallsBackWithoutAJumpAndTheRayReturnsWithTheFace() throws {
        var (rig, room) = SpatialRig.calibrated(SceneLibrary.laptop13, seed: 54)
        let resolver = try XCTUnwrap(rig.session.resolver)
        XCTAssertNotNil(resolver.model.screens.first?.fallback, "calibration should have kept the four-point mapping for this case")
        check(try episode(&room, rig, at: SpatialTarget(display: 1, s: 0.3, t: 0.4), hidden: 1.5), "at the calibration seat")
        XCTAssertEqual(resolver.mode, .ray)
        XCTAssertNil(rig.session.recalibrationHint, "losing the face is not a sign that the room moved")

        room.run(1.5, rig: rig, pose: nil, headTo: HeadPose(midpoint: Vec3(160, -100, 760), yaw: 0.1))
        check(try episode(&room, rig, at: SpatialTarget(display: 1, s: 0.7, t: 0.6), hidden: 1.5), "after moving the chair")
        XCTAssertEqual(resolver.mode, .ray)
        XCTAssertNil(rig.session.recalibrationHint)
        XCTAssertTrue(rig.session.isSpatialActive)
    }
}
