import XCTest
import Diagnostics
import Gestures
import Intent
import Perception

final class ReplayTests: XCTestCase {
    private let center = Point(0.5, 0.5)

    private func kinds(_ result: ReplayResult) -> [String] {
        var out: [String] = []
        for entry in result.actions {
            let name: String
            switch entry.command {
            case .moveCursor: name = "moveCursor"
            case .scroll: name = "scroll"
            case .click(_, let selectWindow): name = selectWindow ? "clickSelectingWindow" : "click"
            case .minimizeSelectedWindow: name = "minimize"
            case .missionControl: name = "missionControl"
            case .grabWindow: name = "grab"
            case .dragWindow: name = "drag"
            case .closeBrowserTab: name = "closeBrowserTab"
            case .spoken: name = "spoken"
            case .releaseWindow, .clearSelection: continue
            }
            if out.last != name || name != "moveCursor" { out.append(name) }
        }
        return out
    }

    func testPointThenPalmThenFistArmsAimsClicksAndMinimizes() throws {
        var script = SyntheticRecording()
        script.hold(1.0) { _ in [SyntheticHand.hand(.point, at: self.center)] }
        script.hold(0.35) { _ in [SyntheticHand.hand(.palm, at: self.center)] }
        script.hold(0.45) { _ in [SyntheticHand.hand(.fist, at: self.center)] }

        let result = try Replay.run(script.recording)

        XCTAssertEqual(kinds(result), ["moveCursor", "clickSelectingWindow", "minimize"])
        // Image (0.5, 0.5) lands in the middle of the 1440 × 900 display.
        guard case .moveCursor(let first) = result.actions.first?.command else { return XCTFail("no cursor move") }
        XCTAssertEqual(first.x, 719.5, accuracy: 0.5)
        XCTAssertEqual(first.y, 449.5, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(result.actions[0].time, 1.75, "arming needs 0.75 s of steady pointing")
        XCTAssertTrue(result.gestureLabels.contains { $0.hasPrefix("ARMED · POINT") })
    }

    func testHandsThatNeverPointCauseNoCommands() throws {
        var script = SyntheticRecording()
        script.hold(0.6) { _ in [SyntheticHand.hand(.fist, at: self.center)] }
        script.hold(0.6) { _ in [SyntheticHand.hand(.palm, at: self.center)] }
        script.hold(0.6) { _ in [SyntheticHand.hand(.fist, at: self.center)] }
        XCTAssertEqual(try Replay.run(script.recording).actions, [])
    }

    func testTwoPalmsThenTwoFistsCloseTheBrowserTab() throws {
        let left = Point(0.3, 0.5), right = Point(0.7, 0.5)
        var script = SyntheticRecording()
        script.hold(0.5) { _ in [SyntheticHand.hand(.palm, at: left), SyntheticHand.hand(.palm, at: right)] }
        script.hold(0.4) { _ in [SyntheticHand.hand(.fist, at: left), SyntheticHand.hand(.fist, at: right)] }
        XCTAssertEqual(kinds(try Replay.run(script.recording)), ["closeBrowserTab"])
    }

    func testTwoClapsOpenMissionControlOnce() throws {
        // Gap between the palm centers, in palm sizes, at each step of two claps.
        let gaps: [(gap: Double, time: Double)] = [(3, 0), (2.4, 0.08), (0.7, 0.16), (0.6, 0.24), (3, 0.32), (2.4, 0.4), (0.7, 0.48)]
        let size = 0.1
        var frames: [HandFrame] = []
        for step in gaps {
            let hands = [-1.0, 1.0].map { side in
                SyntheticHand.hand(.palm, at: Point(0.5 + side * step.gap * size / 2, 0.5), size: size)
            }
            frames.append(HandFrame(source: "cam", time: 1 + step.time, aspectRatio: 1, hands: hands))
        }
        let result = try Replay.run(LandmarkRecording(frames: frames))
        XCTAssertEqual(kinds(result), ["missionControl"])
        XCTAssertEqual(result.actions.first?.time ?? 0, 1.48, accuracy: 1e-9)
    }

    func testLosingTheHandDisarmsAndReleases() throws {
        var script = SyntheticRecording()
        script.hold(1.0) { _ in [SyntheticHand.hand(.point, at: self.center)] }
        script.hold(0.5) { _ in [] }
        let result = try Replay.run(script.recording)
        XCTAssertTrue(result.gestureLabels.contains { $0.hasPrefix("DISARMED · ") })
        XCTAssertEqual(result.commands.last?.command, .clearSelection)
        XCTAssertTrue(result.commands.contains { $0.command == .releaseWindow })
    }

    func testReplayFromADecodedFileMatchesInMemoryReplay() throws {
        var script = SyntheticRecording()
        script.hold(1.0) { _ in [SyntheticHand.hand(.point, at: self.center)] }
        script.hold(0.35) { _ in [SyntheticHand.hand(.palm, at: self.center)] }
        let direct = try Replay.run(script.recording)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-\(UUID().uuidString).tslm")
        try script.recording.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let fromFile = try Replay.run(try LandmarkRecording(contentsOf: url))
        XCTAssertEqual(kinds(fromFile), kinds(direct))
        XCTAssertEqual(fromFile.actions.count, direct.actions.count)
    }

    func testRecordingContextSuppliesDisplaysAndCalibration() throws {
        var session = ReplaySession.standard(cameraID: "cam")
        session.layout = StaticDisplayLayout(displays: [.init(id: 9, name: "Big", frame: CGRect(x: 0, y: 0, width: 3000, height: 2000))])
        session.routes = [Route(cameraID: "cam", displayID: 9, mapping: session.routes[0].mapping)]
        var script = SyntheticRecording()
        script.hold(1.0) { _ in [SyntheticHand.hand(.point, at: self.center)] }
        var recording = script.recording
        recording.context = try session.encoded()
        let result = try Replay.run(recording)
        guard case .moveCursor(let first) = result.actions.first?.command else { return XCTFail("no cursor move") }
        XCTAssertEqual(first.x, 1499.5, accuracy: 0.5)
        XCTAssertEqual(first.y, 999.5, accuracy: 0.5)
    }

    func testEmptyRecordingProducesNothing() throws {
        let result = try Replay.run(LandmarkRecording())
        XCTAssertEqual(result.frames, 0)
        XCTAssertEqual(result.commands, [])
    }

    func testEngineStampsActionLatencyForFramesThatCauseCommands() throws {
        final class Context: IntentContext {
            var isLive = true, isCalibrating = false
            var selectedCameraID: String? = "cam"
            var pinchSensitivity = 0.4
            var routes: [Route] = ReplaySession.standard(cameraID: "cam").routes
        }
        final class Silent: IntentPresenter {
            func setGesture(_ text: String) {}
            func setStatus(_ text: String) {}
            func setCloseTabStatus(_ text: String) {}
            func hideCloseTabStatus() {}
            func showTarget(at point: CGPoint, message: String, live: Bool) {}
            func hideTarget() {}
        }
        let context = Context(), presenter = Silent(), recorder = CommandRecorder()
        let session = ReplaySession.standard(cameraID: "cam")
        let engine = IntentEngine(context: context, executor: recorder, presenter: presenter, layout: session.layout)
        let monitor = LatencyMonitor()
        engine.latency = monitor
        var script = SyntheticRecording(start: MonotonicClock.now() - 2)
        script.hold(1.0) { _ in [SyntheticHand.hand(.point, at: self.center)] }
        for frame in script.frames { engine.process(frame) }
        let snapshot = monitor.snapshot()
        XCTAssertEqual(snapshot.frames, script.frames.count)
        XCTAssertGreaterThan(snapshot.actionSamples, 0)
        XCTAssertNotNil(snapshot.gesture)
        _ = (context, presenter)
    }
}
