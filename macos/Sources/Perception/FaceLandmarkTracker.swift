import Foundation
import CMediaPipe
#if canImport(CoreVideo)
import CoreVideo
#endif

/// MediaPipe Face Landmarker through the same bundled C runtime as the hand tracker: 478 landmarks including both
/// irises, and the facial transformation matrix for head pose. One face, video mode.
public final class FaceLandmarkTracker {
    private let handle: OpaquePointer
    private var lastTimestamp: Int64 = -1
    public let delegate: TrackerDelegate

    /// Asks for `delegate`; a GPU that cannot create the task or run a first frame falls back to the CPU.
    public init(libraryPath: String, modelPath: String, delegate preferred: TrackerDelegate = .cpu) throws {
        func make(_ delegate: TrackerDelegate) throws -> OpaquePointer {
            var error = [CChar](repeating: 0, count: 2048)
            guard let handle = ts_face_create(libraryPath, modelPath, delegate == .gpu ? Int32(TS_DELEGATE_GPU) : Int32(TS_DELEGATE_CPU), &error, error.count) else {
                throw NSError(domain: "FaceTracking", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
            }
            guard delegate == .gpu else { return handle }
            let result = UnsafeMutablePointer<TSFaceResult>.allocate(capacity: 1)
            defer { result.deallocate() }
            let blank = [UInt8](repeating: 0, count: 64 * 64 * 4)
            let status = blank.withUnsafeBufferPointer { ts_face_detect(handle, $0.baseAddress, 64, 64, 256, 0, result, &error, error.count) }
            guard status == 0 else {
                ts_face_close(handle)
                throw NSError(domain: "FaceTracking", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
            }
            return handle
        }
        if preferred == .gpu, let gpu = try? make(.gpu) {
            handle = gpu; delegate = .gpu; lastTimestamp = 0
        } else {
            handle = try make(.cpu); delegate = .cpu
        }
    }
    deinit { ts_face_close(handle) }

    public func detect(bgra: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, time: Double) throws -> [TrackedFace] {
        let result = UnsafeMutablePointer<TSFaceResult>.allocate(capacity: 1)
        defer { result.deallocate() }
        var error = [CChar](repeating: 0, count: 2048)
        let timestamp = max(lastTimestamp + 1, Int64(time * 1000))
        lastTimestamp = timestamp
        let status = ts_face_detect(handle, bgra, Int32(width), Int32(height), Int32(stride), timestamp, result, &error, error.count)
        guard status == 0 else {
            throw NSError(domain: "FaceTracking", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
        }
        guard result.pointee.count > 0 else { return [] }
        return [Self.convert(result)]
    }

    private static func convert(_ result: UnsafeMutablePointer<TSFaceResult>) -> TrackedFace {
        let count = Int(result.pointee.landmark_count)
        let joints = withUnsafeBytes(of: &result.pointee.landmarks) { Array($0.bindMemory(to: TSJoint.self).prefix(count)) }
        let points = joints.map { Point(1 - Double($0.x), Double($0.y)) }
        let usable = points.count == FaceLandmark.count && points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        var transform: [Double]?
        if result.pointee.has_transform != 0 {
            transform = withUnsafeBytes(of: &result.pointee.transform) { Array($0.bindMemory(to: Float.self)).map(Double.init) }
        }
        return TrackedFace(landmarks: usable ? points : [], transform: transform)
    }
}

#if canImport(CoreVideo)
extension FaceLandmarkTracker {
    public func detect(pixelBuffer: CVPixelBuffer, time: Double) throws -> [TrackedFace] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let bytes = CVPixelBufferGetBaseAddress(pixelBuffer) else { return [] }
        return try detect(bgra: bytes.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(pixelBuffer),
                          height: CVPixelBufferGetHeight(pixelBuffer), stride: CVPixelBufferGetBytesPerRow(pixelBuffer), time: time)
    }
}
#endif
