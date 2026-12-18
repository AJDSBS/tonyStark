#if canImport(AVFoundation)
import AVFoundation
import CoreVideo
import Foundation

/// A frame source that reads a video file instead of a camera, so the real hand tracker can run where
/// there is no camera, such as CI. Frames are decoded in order at the file's own timestamps, not paced
/// against the wall clock, so a run gives the same frames and times on a fast or slow machine.
public final class VideoFrameSource: HandFrameSource {
    public enum Failure: Error, Equatable {
        case noVideoTrack, cannotRead(String)
    }

    public var onFrame: ((HandFrame) -> Void)?
    public let url: URL
    private let tracker: HandTracker
    private let sourceID: String
    private let epoch: Double
    private let lock = NSLock()
    private var cancelled = false

    /// `epoch` is added to every presentation time so the first frame is not at time zero.
    public init(url: URL, tracker: HandTracker, source: String = "video", epoch: Double = 1) {
        self.url = url; self.tracker = tracker; sourceID = source; self.epoch = epoch
    }

    /// Reads every frame on a background queue and calls `onFrame` for each.
    public func start() {
        lock.lock(); cancelled = false; lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            _ = try? read { frame in onFrame?(frame) }
        }
    }

    public func stop() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Decodes and tracks the whole file, returning one frame per video frame in presentation order.
    public func readAll() throws -> [HandFrame] {
        var frames: [HandFrame] = []
        try read { frames.append($0) }
        return frames
    }

    private func read(_ deliver: (HandFrame) -> Void) throws {
        let asset = AVURLAsset(url: url)
        guard let track = try Self.firstVideoTrack(of: asset) else { throw Failure.noVideoTrack }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw Failure.cannotRead(error.localizedDescription) }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.cannotRead("The video track cannot be read as BGRA.") }
        reader.add(output)
        guard reader.startReading() else { throw Failure.cannotRead(reader.error?.localizedDescription ?? "Reading did not start.") }
        while !isCancelled, let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = epoch + CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { continue }
            let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
            let hands = try tracker.detect(bgra: base.assumingMemoryBound(to: UInt8.self), width: width, height: height,
                                           stride: CVPixelBufferGetBytesPerRow(pixels), time: time)
            deliver(HandFrame(source: sourceID, time: time, aspectRatio: Double(width) / Double(max(1, height)), hands: hands))
        }
        if reader.status == .failed { throw Failure.cannotRead(reader.error?.localizedDescription ?? "Reading failed.") }
    }

    /// Loads the first video track with the non-deprecated asynchronous API and waits for it, so `read` and
    /// `readAll` stay synchronous. The completion handler runs on an AVFoundation queue, never the caller's,
    /// so waiting here cannot deadlock even when called from the main thread.
    private static func firstVideoTrack(of asset: AVURLAsset) throws -> AVAssetTrack? {
        let result = TrackResult()
        let done = DispatchSemaphore(value: 0)
        asset.loadTracks(withMediaType: .video) { tracks, error in
            result.set(tracks?.first, error)
            done.signal()
        }
        done.wait()
        return try result.get()
    }
}

/// Carries the loaded track out of the `@Sendable` completion handler.
private final class TrackResult: @unchecked Sendable {
    private let lock = NSLock()
    private var track: AVAssetTrack?
    private var error: Error?

    func set(_ track: AVAssetTrack?, _ error: Error?) {
        lock.lock(); defer { lock.unlock() }
        self.track = track; self.error = error
    }

    func get() throws -> AVAssetTrack? {
        lock.lock(); defer { lock.unlock() }
        if let error { throw VideoFrameSource.Failure.cannotRead(error.localizedDescription) }
        return track
    }
}
#endif
