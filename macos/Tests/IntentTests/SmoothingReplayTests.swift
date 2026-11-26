import XCTest
import Gestures
import Intent
import Perception

/// The engine's cursor, through replayed recordings: where the pointer goes and when.
final class SmoothingReplayTests: XCTestCase {
    private func replay(_ recording: LandmarkRecording, smoothing: CursorSmoothing) -> (ReplayEngine, [TimedCommand]) {
        let engine = ReplayEngine(session: .standard(cameraID: "cam"), smoothing: smoothing)
        var next = recording.frames[0].time + Replay.tick
        for frame in recording.frames {
            while next < frame.time { engine.expire(wall: next); next += Replay.tick }
            engine.process(frame, wall: frame.time)
        }
        return (engine, engine.commands)
    }

    private func pointing(seconds: Double, path: @escaping (Double) -> Point) -> LandmarkRecording {
        var script = SyntheticRecording()
        script.hold(seconds) { t in [SyntheticHand.hand(.point, at: path(t))] }
        return script.recording
    }

    func testTheSmoothedCursorIsAvailableWhileAimingAndGoneAfterTheHandLeaves() throws {
        let recording = pointing(seconds: 1.5) { _ in Point(0.5, 0.5) }
        let (engine, _) = replay(recording, smoothing: .smooth(.standard))
        let last = recording.frames.last!.time
        let position = try XCTUnwrap(engine.engine.cursor(at: last))
        XCTAssertEqual(position.x, 719.5, accuracy: 1)
        XCTAssertEqual(position.y, 449.5, accuracy: 1)
        engine.expire(wall: last + 1)
        XCTAssertNil(engine.engine.cursor(at: last + 1), "the hand was lost, so there is no cursor to draw")
    }

    func testAStaleCursorDrawsNothing() throws {
        let recording = pointing(seconds: 1.5) { _ in Point(0.5, 0.5) }
        let (engine, _) = replay(recording, smoothing: .smooth(.standard))
        let last = recording.frames.last!.time
        XCTAssertNotNil(engine.engine.cursor(at: last + 0.2))
        XCTAssertNil(engine.engine.cursor(at: last + 0.4), "no frames for 0.4 s: the hand is gone, so the pointer must not keep being placed")
    }

    func testADisplayRateRendererTakesOverMovingThePointerOnlyWhenSmoothing() {
        let recording = pointing(seconds: 1.5) { t in Point(0.4 + 0.1 * t, 0.5) }
        func moves(_ smoothing: CursorSmoothing) -> Int {
            let engine = ReplayEngine(session: .standard(cameraID: "cam"), smoothing: smoothing)
            engine.engine.rendersCursorExternally = true
            var next = recording.frames[0].time + Replay.tick
            for frame in recording.frames {
                while next < frame.time { engine.expire(wall: next); next += Replay.tick }
                engine.process(frame, wall: frame.time)
            }
            return engine.commands.filter { if case .moveCursor = $0.command { return true } else { return false } }.count
        }
        XCTAssertEqual(moves(.smooth(.standard)), 0, "the renderer moves the pointer, so the engine must not as well")
        XCTAssertGreaterThan(moves(.legacy), 10, "without smoothing there is no renderer and the engine still moves the pointer")
    }

    func testLegacySmoothingLeavesTheTrackEmptyAndTheCommandsAsBefore() {
        let recording = pointing(seconds: 1.5) { t in Point(0.4 + 0.1 * t, 0.5) }
        let (legacy, legacyCommands) = replay(recording, smoothing: .legacy)
        XCTAssertNil(legacy.engine.cursor(at: recording.frames.last!.time))
        XCTAssertFalse(legacyCommands.isEmpty)
    }

    func testMoveCommandsStillFollowTheFilteredAimInBothModes() {
        let recording = pointing(seconds: 2.0) { t in Point(0.4 + 0.1 * t, 0.5) }
        for smoothing in [CursorSmoothing.legacy, .smooth(.standard)] {
            let (_, commands) = replay(recording, smoothing: smoothing)
            let moves = commands.compactMap { entry -> CGPoint? in
                if case .moveCursor(let p) = entry.command { return p }
                return nil
            }
            XCTAssertGreaterThan(moves.count, 10)
            XCTAssertEqual(moves, moves.sorted { $0.x < $1.x }, "the aim moves right, so the cursor never steps back")
        }
    }

    func testChangingSmoothingRestartsAiming() throws {
        let recording = pointing(seconds: 1.5) { _ in Point(0.5, 0.5) }
        let (engine, _) = replay(recording, smoothing: .smooth(.standard))
        XCTAssertNotNil(engine.engine.cursor(at: recording.frames.last!.time))
        engine.engine.smoothing = .legacy
        XCTAssertNil(engine.engine.cursor(at: recording.frames.last!.time))
    }

    func testCursorSampledAtDisplayRateMovesSmoothlyBetweenTrackerFrames() throws {
        let recording = pointing(seconds: 4.0) { t in Point(0.3 + 0.1 * t, 0.5) }
        let engine = ReplayEngine(session: .standard(cameraID: "cam"), smoothing: .smooth(.standard))
        var positions: [Double] = []
        var next = recording.frames[0].time + Replay.tick
        for (index, frame) in recording.frames.enumerated() {
            while next < frame.time { engine.expire(wall: next); next += Replay.tick }
            engine.process(frame, wall: frame.time)
            guard index > 40, index < recording.frames.count - 1 else { continue }
            let following = recording.frames[index + 1].time
            for tick in stride(from: frame.time, to: following, by: 1.0 / 120) {
                if let p = engine.engine.cursor(at: tick) { positions.append(p.x) }
            }
        }
        XCTAssertGreaterThan(positions.count, 100)
        let steps = zip(positions, positions.dropFirst()).map { $1 - $0 }
        XCTAssertGreaterThan(Set(positions.map { ($0 * 1000).rounded() }).count, (recording.frames.count - 40) * 2,
                             "more distinct positions than tracker frames: the cursor is drawn between frames")
        XCTAssertLessThan(steps.max()!, 6, "no jumps: 0.1 widths per second is 256 pt/s, or about 2 pt per 120 Hz refresh")
    }
}
