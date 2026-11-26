import XCTest
import Perception

final class LandmarkRecordingTests: XCTestCase {
    private func hand(_ seed: Double, handedness: Handedness = .right, missing: Set<String> = []) -> TrackedHand {
        var image: [String: Point] = [:], world: [String: Point3D] = [:]
        for (i, name) in TrackedHand.jointNames.enumerated() where !missing.contains(name) {
            image[name] = Point(0.25 + seed + Double(i) / 100, 0.5 - Double(i) / 200)
            world[name] = Point3D(Double(i) / 50 - 0.2, seed, -Double(i) / 100)
        }
        return TrackedHand(image: image, world: world, handedness: handedness)
    }

    private func assertClose(_ a: TrackedHand, _ b: TrackedHand, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.handedness, b.handedness, file: file, line: line)
        XCTAssertEqual(Set(a.image.keys), Set(b.image.keys), file: file, line: line)
        XCTAssertEqual(Set(a.world.keys), Set(b.world.keys), file: file, line: line)
        for (name, p) in a.image {
            XCTAssertEqual(p.x, b.image[name]?.x ?? .nan, accuracy: 1e-6, file: file, line: line)
            XCTAssertEqual(p.y, b.image[name]?.y ?? .nan, accuracy: 1e-6, file: file, line: line)
        }
        for (name, p) in a.world {
            XCTAssertEqual(p.z, b.world[name]?.z ?? .nan, accuracy: 1e-6, file: file, line: line)
        }
    }

    func testRoundTripKeepsFramesHandsAndMissingJoints() throws {
        let frames = [
            HandFrame(source: "cam-A", time: 12.5, aspectRatio: 4.0 / 3, hands: [hand(0), hand(0.3, handedness: .left)]),
            HandFrame(source: "cam-B", time: 12.54, aspectRatio: 16.0 / 9, hands: []),
            HandFrame(source: "cam-A", time: 12.58, aspectRatio: 4.0 / 3, hands: [hand(0.1, handedness: .unknown, missing: ["thumbTip", "littleDIP"])])
        ]
        let context = Data("{\"note\":\"kept\"}".utf8)
        let decoded = try LandmarkRecording(decoding: LandmarkRecording(context: context, frames: frames).encoded())
        XCTAssertEqual(decoded.context, context)
        XCTAssertEqual(decoded.frames.count, 3)
        for (a, b) in zip(frames, decoded.frames) {
            XCTAssertEqual(a.source, b.source)
            XCTAssertEqual(a.time, b.time)
            XCTAssertEqual(a.aspectRatio, b.aspectRatio, accuracy: 1e-6)
            XCTAssertEqual(a.hands.count, b.hands.count)
            for (x, y) in zip(a.hands, b.hands) { assertClose(x, y) }
        }
        XCTAssertNil(decoded.frames[2].hands[0].image["thumbTip"])
    }

    func testOneHandFrameIsCompact() {
        let frame = HandFrame(source: "cam", time: 1, aspectRatio: 1, hands: [hand(0)])
        XCTAssertLessThan(LandmarkRecording.record(frame).count, 450)
    }

    func testRecorderStreamsFramesToDisk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-\(UUID().uuidString)/take.tslm")
        let recorder = try LandmarkRecorder(url: url, context: Data([1, 2, 3]))
        recorder.append(HandFrame(source: "cam", time: 1, aspectRatio: 1, hands: [hand(0)]))
        recorder.append(HandFrame(source: "cam", time: 1.04, aspectRatio: 1, hands: []))
        recorder.close()
        XCTAssertEqual(recorder.frameCount, 2)
        let loaded = try LandmarkRecording(contentsOf: url)
        XCTAssertEqual(loaded.frames.map(\.time), [1, 1.04])
        XCTAssertEqual(loaded.context, Data([1, 2, 3]))
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func testRejectsForeignAndTruncatedFiles() throws {
        XCTAssertThrowsError(try LandmarkRecording(decoding: Data("nope".utf8))) {
            XCTAssertEqual($0 as? LandmarkRecording.Failure, .notARecording)
        }
        var data = LandmarkRecording(frames: [HandFrame(source: "cam", time: 1, aspectRatio: 1, hands: [hand(0)])]).encoded()
        data.removeLast(5)
        XCTAssertThrowsError(try LandmarkRecording(decoding: data)) {
            XCTAssertEqual($0 as? LandmarkRecording.Failure, .truncated)
        }
        var future = LandmarkRecording().encoded()
        future[4] = 9
        XCTAssertThrowsError(try LandmarkRecording(decoding: future)) {
            XCTAssertEqual($0 as? LandmarkRecording.Failure, .unsupportedVersion(9))
        }
    }
}
