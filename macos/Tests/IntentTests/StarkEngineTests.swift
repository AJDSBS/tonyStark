import XCTest
import Gestures
import Intent
import Perception

final class StarkEngineTests: XCTestCase {
    private func layout(_ frames: [CGRect]) -> StaticDisplayLayout {
        StaticDisplayLayout(displays: frames.enumerated().map { .init(id: DisplayID($0.offset + 1), name: "D\($0.offset + 1)", frame: $0.element) })
    }

    func testNeighborIsTheNearestOverlappingDisplayOnThatSide() {
        let desk = layout([CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                           CGRect(x: -1280, y: 100, width: 1280, height: 720)])
        XCTAssertEqual(desk.neighbor(of: 1, toward: .right), 2)
        XCTAssertEqual(desk.neighbor(of: 1, toward: .left), 3)
        XCTAssertEqual(desk.neighbor(of: 2, toward: .left), 1)
        XCTAssertNil(desk.neighbor(of: 2, toward: .right), "a flick toward the edge of the desktop is no flick")
        XCTAssertNil(desk.neighbor(of: 3, toward: .left))
        XCTAssertEqual(desk.display(containing: CGPoint(x: 2000, y: 500)), 2)
        XCTAssertNil(desk.display(containing: CGPoint(x: 4000, y: 500)))
    }

    func testDisplayAboveOrBelowIsNotASideNeighbor() {
        let stacked = layout([CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 100, y: -900, width: 1440, height: 900)])
        XCTAssertNil(stacked.neighbor(of: 1, toward: .right))
        XCTAssertNil(stacked.neighbor(of: 1, toward: .left))
    }

    private func replay(depth: (Double) -> Double) throws -> ReplayResult {
        var script = SyntheticRecording(fps: 30)
        script.hold(1.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.1)] }
        script.hold(0.3) { s in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: depth(s))] }
        script.hold(0.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: depth(1))] }
        return try Replay.run(script.recording)
    }

    func testPalmPushedAtTheCameraDismissesAndTheHUDIsTold() throws {
        let result = try replay { s in 0.1 * (1 + 0.8 * min(1, s / 0.3)) }
        XCTAssertEqual(result.actions.filter { $0.command == .dismiss }.count, 1)
        XCTAssertTrue(result.hologramEvents.contains { $0.event == .dismissed })
        XCTAssertTrue(result.hologramEvents.contains { $0.event == .recognized("push") })
    }

    func testLeaningInDoesNotDismiss() throws {
        var script = SyntheticRecording(fps: 30)
        script.hold(1.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.1)] }
        script.hold(2.0) { s in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.1 * (1 + 0.25 * s / 2))] }
        script.hold(0.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.125)] }
        let result = try Replay.run(script.recording)
        XCTAssertFalse(result.actions.contains { $0.command == .dismiss })
        XCTAssertTrue(result.hologramEvents.isEmpty)
    }

    func testPreviewModeShowsTheEventButPerformsNoCommand() throws {
        var script = SyntheticRecording(fps: 30)
        script.hold(1.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.1)] }
        script.hold(0.3) { s in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.1 * (1 + 0.8 * min(1, s / 0.3)))] }
        script.hold(0.8) { _ in [SyntheticHand.hand(.palm, at: Point(0.5, 0.55), size: 0.18)] }
        var session = ReplaySession.standard(cameraID: "cam")
        session.live = false
        let result = try Replay.run(script.recording, session: session)
        XCTAssertFalse(result.actions.contains { $0.command == .dismiss })
        XCTAssertTrue(result.hologramEvents.contains { $0.event == .dismissed })
    }
}
