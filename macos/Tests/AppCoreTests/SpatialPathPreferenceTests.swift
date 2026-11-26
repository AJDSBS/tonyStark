import XCTest
import AppCore
import Gestures
import Intent
import Perception
import Settings
import Simulation
import Spatial
import SpatialSimulation

/// The pointing choice on the app path: spatial pointing or the four-point mapping that stays as the explicit fallback, what
/// survives a relaunch (the choice and the screen model, in the settings store) and what a rearranged desktop does to both.
final class SpatialPathPreferenceTests: XCTestCase {
    private let probes = [(0.2, 0.3), (0.8, 0.3), (0.5, 0.55), (0.25, 0.8), (0.75, 0.75)]

    /// The cursor the engine draws after the person points at each probe, as the distance from where they meant.
    private func errors(_ room: inout SpatialRoom, _ rig: SpatialRig, file: StaticString = #filePath, line: UInt = #line) -> [Double] {
        var out: [Double] = []
        for (s, t) in probes {
            let target = SpatialTarget(display: 1, s: s, t: t)
            guard let cursor = room.point(at: target, rig: rig, settle: 0.8, hold: 1.0) else {
                XCTFail("no cursor while pointing at \(s), \(t)", file: file, line: line); continue
            }
            out.append(distance(cursor, room.desktopPoint(target)))
            room.run(0.4, rig: rig, pose: nil)
        }
        return out
    }

    /// Whether the cursor's x and y order follows the hand over the probes, which is what "still follows the hand" means.
    private func follows(_ room: inout SpatialRoom, _ rig: SpatialRig) -> Bool {
        var seen: [(target: CGPoint, cursor: CGPoint)] = []
        for (s, t) in probes {
            let target = SpatialTarget(display: 1, s: s, t: t)
            if let cursor = room.point(at: target, rig: rig, settle: 0.8, hold: 1.0) { seen.append((room.desktopPoint(target), cursor)) }
            room.run(0.4, rig: rig, pose: nil)
        }
        guard seen.count == probes.count else { return false }
        return seen.allSatisfy { a in seen.allSatisfy { b in
            (a.target.x - b.target.x) * (a.cursor.x - b.cursor.x) >= 0 && (a.target.y - b.target.y) * (a.cursor.y - b.cursor.y) >= 0
        } }
    }

    private func installFourPointRoute(_ rig: SpatialRig) throws {
        let model = try XCTUnwrap(SpatialModelStore(store: rig.store).model(forCamera: "sim"))
        let mapping = try XCTUnwrap(model.screens.first?.fallback, "calibration saved no four-point mapping")
        CalibrationStore(store: rig.store).save([SavedCalibration(cameraID: "sim", displayID: 1, desktopSignature: "test-desktop", mapping: mapping)])
    }

    private func format(_ values: [Double]) -> String { values.map { String(Int($0)) }.joined(separator: ", ") }

    func testFourPointRemovesTheResolverAndSpatialRestoresItFromTheSavedModel() throws {
        var (rig, room) = SpatialRig.calibrated(SceneLibrary.laptop13, seed: 51)
        try installFourPointRoute(rig)
        let saved = try XCTUnwrap(SpatialModelStore(store: rig.store).model(forCamera: "sim"))
        XCTAssertEqual(rig.session.preference, .spatial)
        let resolver = try XCTUnwrap(rig.session.resolver)
        XCTAssertEqual(resolver.model, saved)
        XCTAssertTrue(rig.engine.aimResolver === resolver)
        let spatial = errors(&room, rig)
        XCTAssertEqual(resolver.mode, .ray)

        rig.session.setPreference(.fourPoint)
        XCTAssertEqual(rig.session.preference, .fourPoint)
        XCTAssertNil(rig.session.resolver)
        XCTAssertNil(rig.engine.aimResolver)
        XCTAssertFalse(rig.session.isSpatialActive)
        XCTAssertEqual(SpatialModelStore(store: rig.store).preference, .fourPoint)
        XCTAssertEqual(SpatialModelStore(store: rig.store).model(forCamera: "sim"), saved, "choosing the fallback must not throw the screen model away")
        var checked = false
        rig.session.beginAimCheck(displayID: 1) { _ in checked = true }
        let fourPoint = errors(&room, rig)
        XCTAssertFalse(checked, "there is no ray to check without the spatial pointer")
        XCTAssertNil(rig.session.resolver)
        XCTAssertTrue(follows(&room, rig), "the four-point route should still move the cursor with the hand")
        print("spatial-path pointing choice: spatial errors [\(format(spatial))] points, four-point errors [\(format(fourPoint))] points on a 1470-wide screen")
        XCTAssertEqual(fourPoint.count, probes.count)
        XCTAssertLessThan(fourPoint.max() ?? .infinity, 250)

        rig.session.setPreference(.spatial)
        XCTAssertEqual(rig.session.preference, .spatial)
        let restored = try XCTUnwrap(rig.session.resolver, "choosing spatial pointing should bring the resolver back")
        XCTAssertEqual(restored.model, saved)
        XCTAssertTrue(rig.engine.aimResolver === restored)
        XCTAssertTrue(rig.session.isSpatialActive)
        let again = errors(&room, rig)
        print("spatial-path spatial pointing restored: errors [\(format(again))] points")
        XCTAssertEqual(restored.mode, .ray)
        XCTAssertLessThan(again.max() ?? .infinity, 100)
    }

    func testThePreferenceAndTheModelSurviveANewSessionOnTheSameStore() throws {
        var (first, room) = SpatialRig.calibrated(SceneLibrary.laptop13, seed: 52)
        try installFourPointRoute(first)
        let saved = try XCTUnwrap(first.session.resolver?.model)

        let second = SpatialRig(scene: first.scene, store: first.store, builtInCamera: true)
        XCTAssertEqual(second.session.preference, .spatial)
        XCTAssertNil(second.session.resolver, "nothing is attached before the host restores it")
        XCTAssertTrue(second.session.restoreSpatialPointing())
        XCTAssertEqual(second.session.resolver?.model, saved)
        let relaunched = errors(&room, second)
        XCTAssertEqual(second.session.resolver?.mode, .ray)
        XCTAssertLessThan(relaunched.max() ?? .infinity, 100)
        second.session.setPreference(.fourPoint)

        let third = SpatialRig(scene: first.scene, store: first.store, builtInCamera: true)
        XCTAssertEqual(third.session.preference, .fourPoint, "the choice of the four-point mapping should survive a relaunch")
        XCTAssertFalse(third.session.restoreSpatialPointing())
        XCTAssertNil(third.session.resolver)
        XCTAssertNil(third.engine.aimResolver)
        XCTAssertTrue(follows(&room, third))
        XCTAssertEqual(SpatialModelStore(store: third.store).model(forCamera: "sim"), saved, "the model stays saved while the fallback is chosen")
        third.session.setPreference(.spatial)
        XCTAssertEqual(third.session.resolver?.model, saved)
        XCTAssertEqual(SpatialModelStore(store: third.store).preference, .spatial)
    }

    func testADesktopThatNoLongerMatchesTheModelGivesNoResolverAndARecalibrationHint() throws {
        var (first, room) = SpatialRig.calibrated(SceneLibrary.laptop13, seed: 53)
        try installFourPointRoute(first)

        let relaunched = SpatialRig(scene: first.scene, store: first.store, builtInCamera: true)
        relaunched.displays.moved[1] = DesktopRect(x: 0, y: 0, width: 1728, height: 1117)
        XCTAssertFalse(relaunched.session.restoreSpatialPointing())
        XCTAssertNil(relaunched.session.resolver)
        XCTAssertNil(relaunched.engine.aimResolver)
        XCTAssertFalse(relaunched.session.isSpatialActive)
        let hint = try XCTUnwrap(relaunched.session.recalibrationHint)
        XCTAssertTrue(hint.contains("screens moved"), hint)
        XCTAssertEqual(relaunched.recalibrationRaised, [hint])
        XCTAssertNotNil(SpatialModelStore(store: relaunched.store).model(forCamera: "sim"), "the old model is kept until the user calibrates again")
        XCTAssertTrue(follows(&room, relaunched), "with no resolver the four-point route should still follow the hand")

        relaunched.session.setPreference(.spatial)
        XCTAssertNil(relaunched.session.resolver)
        XCTAssertEqual(relaunched.recalibrationRaised.count, 2, "asking for spatial pointing again repeats the hint")
        relaunched.session.dismissRecalibrationHint()
        XCTAssertNil(relaunched.session.recalibrationHint)

        relaunched.displays.moved[1] = nil
        XCTAssertTrue(relaunched.session.restoreSpatialPointing(), "putting the screens back should make the old model valid again")
        XCTAssertNotNil(relaunched.session.resolver)
    }
}
