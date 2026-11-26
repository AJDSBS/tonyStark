import XCTest
import Gestures
import Perception
@testable import Spatial

/// Builds exact calibration samples from a known world, so the solver's answer can be compared with the truth.
struct SyntheticRoom {
    var screens: [(screen: CalibrationScreen, plane: ScreenPlane)]
    var user: UserGeometry
    var interocular = 63.0

    static func laptopAndMonitor(mount: Bool = true) -> SyntheticRoom {
        let tilt = 1.0 * .pi / 180
        let down = Vec3(0, cos(tilt), sin(tilt))
        let laptop = ScreenPlane(centre: Vec3(0, 10, 0) + down * 98, right: Vec3(-1, 0, 0), down: down, widthMM: 302, heightMM: 196)
        let a = -28.0 * .pi / 180
        let monitor = ScreenPlane(centre: Vec3(-500, -90, -90), right: Vec3(-cos(a), 0, -sin(a)), down: Vec3(0, 1, 0), widthMM: 597, heightMM: 336)
        return SyntheticRoom(screens: [
            (CalibrationScreen(displayID: 1, bounds: DesktopRect(x: 0, y: 0, width: 1512, height: 982),
                               size: PhysicalSize(widthMM: 302, heightMM: 196, source: .reported), cameraMount: mount ? .builtIn : nil), laptop),
            (CalibrationScreen(displayID: 2, bounds: DesktopRect(x: 1512, y: -300, width: 2560, height: 1440),
                               size: PhysicalSize(widthMM: 597, heightMM: 336, source: .reported)), monitor)
        ], user: UserGeometry(eyeScale: 1.06, handScale: 0.92, sightingBlend: 0.9, depthScale: 1.05))
    }

    /// Raw tracker positions for a user whose eye midpoint is at `eye`, pointing at `target` on screen `index`.
    func sample(_ index: Int, target: Point, eye: Vec3, seat: Int, reach: Double = 300, aimError: Vec3 = .zero) -> CalibrationSample {
        let left = eye + Vec3(interocular / 2, 0, 0), right = eye - Vec3(interocular / 2, 0, 0)
        let sighting = Vec3.mix(left, right, user.sightingBlend)
        let point = screens[index].plane.point(s: target.x, t: target.y)
        let direction = (Mat3.rotation(aimError) * (point - sighting)).normalized
        let tip = sighting + direction * reach
        func raw(_ p: Vec3, _ scale: Double) -> Vec3 { Vec3(p.x / scale, p.y / scale, p.z / user.depthScale / scale) }
        return CalibrationSample(displayID: screens[index].screen.displayID, target: target, leftEye: raw(left, user.eyeScale),
                                 rightEye: raw(right, user.eyeScale), fingertip: raw(tip, user.handScale),
                                 fingertipImage: Point(0.5 + tip.x / 1000, 0.5 + tip.y / 1000), seat: seat)
    }

    func samples(seats: [Vec3], targets: [Point] = ScreenCalibrationSession.Configuration.standard.firstSeatTargets) -> [CalibrationSample] {
        seats.enumerated().flatMap { seat, eye in
            screens.indices.flatMap { i in targets.map { sample(i, target: $0, eye: eye, seat: seat) } }
        }
    }
}

final class CalibrationSolverTests: XCTestCase {
    let camera = CameraIntrinsics.assumed(width: 640, height: 480)

    func testRecoversScreensAndUserFromExactSamples() throws {
        let room = SyntheticRoom.laptopAndMonitor()
        let samples = room.samples(seats: [Vec3(-150, -130, 600), Vec3(30, -130, 600)])
        let solution = try ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera).get()
        for (solved, truth) in zip(solution.model.screens, room.screens) {
            XCTAssertLessThan(solved.plane.centre.distance(to: truth.plane.centre), 10, "display \(solved.displayID) centre")
            XCTAssertLessThan(solved.plane.inward.angle(to: truth.plane.inward) * 180 / .pi, 1.5, "display \(solved.displayID) normal")
            XCTAssertLessThan(solved.plane.right.angle(to: truth.plane.right) * 180 / .pi, 1.5, "display \(solved.displayID) right")
            XCTAssertEqual(solved.plane.widthMM, truth.plane.widthMM, accuracy: 10)
        }
        XCTAssertEqual(solution.model.user.sightingBlend, room.user.sightingBlend, accuracy: 0.1)
        XCTAssertLessThan(solution.model.residualDegrees, 0.1)
        XCTAssertTrue(solution.rejected.isEmpty)
    }

    func testRejectsMisaimedTargetsAndStaysAccurateWithAimingNoise() throws {
        let room = SyntheticRoom.laptopAndMonitor()
        var samples: [CalibrationSample] = []
        var misaimed: Set<Int> = []
        let targets = ScreenCalibrationSession.Configuration.standard.firstSeatTargets
        var k = 0
        for (seat, eye) in [Vec3(-150, -130, 600), Vec3(30, -130, 600)].enumerated() {
            for i in room.screens.indices {
                for target in targets {
                    let wobble = Double((k * 7919) % 13) / 13 - 0.5
                    var error = Vec3(wobble, -wobble * 0.7, 0) * (0.4 * .pi / 180)
                    if k == 3 || k == 12 { error = Vec3(0.12, 0.05, 0); misaimed.insert(samples.count) }
                    samples.append(room.sample(i, target: target, eye: eye, seat: seat, aimError: error))
                    k += 1
                }
            }
        }
        let solution = try ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera).get()
        XCTAssertEqual(Set(solution.rejected), misaimed)
        for (solved, truth) in zip(solution.model.screens, room.screens) {
            XCTAssertLessThan(solved.plane.centre.distance(to: truth.plane.centre), 30, "display \(solved.displayID) centre")
            XCTAssertLessThan(solved.plane.inward.angle(to: truth.plane.inward) * 180 / .pi, 5, "display \(solved.displayID) normal")
        }
        XCTAssertLessThan(solution.model.residualDegrees, 0.6)
    }

    func testAScreenOfUnknownSizeNeedsASecondSeat() {
        var room = SyntheticRoom.laptopAndMonitor()
        room.screens[1].screen.size = PhysicalSize(widthMM: 597, heightMM: 336, source: .assumedDensity)
        let samples = room.samples(seats: [Vec3(-150, -130, 600)])
        XCTAssertEqual(ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera),
                       .failure(.needsSecondSeat))
    }

    func testTooFewTargetsOnAScreenFails() {
        let room = SyntheticRoom.laptopAndMonitor()
        let samples = room.samples(seats: [Vec3(-150, -130, 600), Vec3(30, -130, 600)]).filter { $0.displayID != 2 || $0.seat == 0 && $0.target.x < 0.5 }
        XCTAssertEqual(ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera),
                       .failure(.notEnoughSamples(displayID: 2)))
    }

    func testInconsistentPointingIsRefusedRatherThanSolved() {
        let room = SyntheticRoom.laptopAndMonitor()
        var state: UInt64 = 0x9E3779B97F4A7C15
        func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        let samples = [Vec3(-150, -130, 600), Vec3(30, -130, 600)].enumerated().flatMap { seat, eye in
            room.screens.indices.flatMap { i in
                ScreenCalibrationSession.Configuration.standard.firstSeatTargets.map { target -> CalibrationSample in
                    let a = uniform() * 2 * .pi
                    return room.sample(i, target: target, eye: eye, seat: seat, aimError: Vec3(cos(a), sin(a), 0) * (12 * .pi / 180))
                }
            }
        }
        let result = ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera)
        guard case .failure = result else {
            let sol = try! result.get()
            return XCTFail("12° of scattered aiming error should not produce a calibration; it gave \(sol.model.residualDegrees)° rms with user \(sol.model.user)")
        }
    }

    func testSolvedModelRoundTripsAndRejectsOtherVersions() throws {
        let room = SyntheticRoom.laptopAndMonitor()
        let samples = room.samples(seats: [Vec3(-150, -130, 600), Vec3(30, -130, 600)])
        let model = try ScreenCalibrationSolver.solve(screens: room.screens.map(\.screen), samples: samples, cameraID: "c", intrinsics: camera).get().model
        XCTAssertEqual(try SpatialModel.decode(model.encoded()), model)
        var other = model
        other.version = SpatialModel.currentVersion + 1
        XCTAssertThrowsError(try SpatialModel.decode(JSONEncoder().encode(other)))
        XCTAssertTrue(model.matches(desktop: room.screens.map { ($0.screen.displayID, $0.screen.bounds) }))
        XCTAssertFalse(model.matches(desktop: [(1, room.screens[0].screen.bounds)]))
        XCTAssertNotNil(model.screen(1)?.fallback, "the Phase 0 four-point mapping is kept as the fallback")
    }
}
