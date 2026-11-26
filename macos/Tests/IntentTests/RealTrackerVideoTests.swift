#if canImport(AVFoundation) && canImport(ImageIO)
import AVFoundation
import CoreGraphics
import ImageIO
import XCTest
import Gestures
import Intent
import Perception

/// The real MediaPipe runtime on real photographs, decoded from a video file the way a camera frame would arrive.
/// These need a Mac, the downloaded runtime (scripts/fetch-tracker.py) and the downloaded photographs
/// (scripts/fetch-fixtures.sh), and skip when either is missing.
final class RealTrackerVideoTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let fps = 30
    private static let side = 480

    private func tracker() throws -> MediaPipeTracker {
        let assets = Self.root.appendingPathComponent("vendor/mediapipe")
        guard FileManager.default.fileExists(atPath: assets.appendingPathComponent("libmediapipe.dylib").path) else {
            throw XCTSkip("Run python3 scripts/fetch-tracker.py to exercise the native runtime")
        }
        return try MediaPipeTracker(libraryPath: assets.appendingPathComponent("libmediapipe.dylib").path,
                                    modelPath: assets.appendingPathComponent("hand_landmarker.task").path, delegate: .cpu)
    }

    private func photo(_ name: String) throws -> CGImage {
        let directory = ProcessInfo.processInfo.environment["TONYSTARK_FIXTURES"].map { URL(fileURLWithPath: $0) }
            ?? Self.root.appendingPathComponent("vendor/fixtures")
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Run bash scripts/fetch-fixtures.sh for \(name)") }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func pixels(of image: CGImage) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Self.side, Self.side, kCVPixelFormatType_32BGRA, nil, &buffer)
        let target = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(target, [])
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(target), width: Self.side, height: Self.side,
                                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(target),
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        let scale = min(Double(Self.side) / Double(image.width), Double(Self.side) / Double(image.height))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        context.draw(image, in: CGRect(x: (Double(Self.side) - width) / 2, y: (Double(Self.side) - height) / 2, width: width, height: height))
        return target
    }

    /// Writes each photograph as a still held for its number of seconds, at 30 frames per second.
    private func movie(_ segments: [(String, Double)]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.side, AVVideoHeightKey: Self.side])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.side, kCVPixelBufferHeightKey as String: Self.side])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var index: Int64 = 0
        for (name, seconds) in segments {
            let frame = try pixels(of: try photo(name))
            for _ in 0..<Int(seconds * Double(Self.fps)) {
                while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
                XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: index, timescale: CMTimeScale(Self.fps))))
                index += 1
            }
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func pose(_ frame: HandFrame) -> Pose? {
        frame.hands.first.flatMap { SpatialHandGeometry(image: $0.image, world: $0.world).sample()?.pose }
    }

    func testFramesComeBackInOrderAtTheFilesOwnTimestamps() throws {
        let frames = try VideoFrameSource(url: try movie([("pointing_up.jpg", 1)]), tracker: try tracker(), epoch: 10).readAll()
        XCTAssertEqual(frames.count, Self.fps)
        XCTAssertEqual(frames[0].time, 10, accuracy: 1e-6)
        for pair in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(pair.1.time - pair.0.time, 1.0 / Double(Self.fps), accuracy: 1e-3)
        }
        XCTAssertEqual(frames[0].aspectRatio, 1, accuracy: 1e-6)
    }

    func testTheRealTrackerSeesAPointingHandThenAFistInDecodedVideo() throws {
        let frames = try VideoFrameSource(url: try movie([("pointing_up.jpg", 1), ("fist.jpg", 1)]), tracker: try tracker()).readAll()
        let pointing = frames[5..<25].map(pose), fist = frames[35..<55].map(pose)
        XCTAssertGreaterThanOrEqual(pointing.filter { $0 == .point }.count, 16, "pointing frames: \(pointing)")
        XCTAssertEqual(fist.filter { $0 == .point }.count, 0, "a fist must never read as a point: \(fist)")
        XCTAssertGreaterThanOrEqual(frames[35..<55].filter { !$0.hands.isEmpty }.count, 14, "the fist is found as a hand")
    }

    private func commands(for segments: [(String, Double)]) throws -> [TimedCommand] {
        let frames = try VideoFrameSource(url: try movie(segments), tracker: try tracker(), source: "cam").readAll()
        let engine = ReplayEngine(session: .standard(cameraID: "cam"), smoothing: .smooth(.standard))
        var next = frames[0].time + Replay.tick
        for frame in frames {
            while next < frame.time { engine.expire(wall: next); next += Replay.tick }
            engine.process(frame, wall: frame.time)
        }
        return engine.commands
    }

    func testAHeldPointInVideoArmsTheEngineAndMovesTheCursorOnScreen() throws {
        let moves = try commands(for: [("pointing_up.jpg", 2.5)]).compactMap { entry -> CGPoint? in
            if case .moveCursor(let p) = entry.command { return p }
            return nil
        }
        XCTAssertGreaterThan(moves.count, 5, "a point held for 2.5 s arms after 0.75 s and then moves the cursor")
        XCTAssertTrue(moves.allSatisfy { CGRect(x: 0, y: 0, width: 1440, height: 900).contains($0) })
    }

    func testAFistInVideoNeverMovesOrClicks() throws {
        let issued = try commands(for: [("fist.jpg", 2.5)]).filter { entry in
            if case .moveCursor = entry.command { return true }
            if case .click = entry.command { return true }
            return false
        }
        XCTAssertTrue(issued.isEmpty, "\(issued)")
    }
}
#endif
