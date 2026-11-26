import Foundation
import CMediaPipe
#if canImport(CoreVideo)
import CoreVideo
#endif

public final class MediaPipeTracker: HandTracker {
    private let handle: OpaquePointer
    private var lastTimestamp: Int64 = -1
    /// Which delegate runs the model, and why, if it is not the GPU that was asked for.
    public let delegate: DelegateOutcome

    /// With `.automatic` the GPU is tried first and a failed creation or first detection falls back to the CPU.
    /// `gpuProbe` remembers a GPU attempt that crashed or failed so later launches go straight to the CPU.
    public init(libraryPath: String, modelPath: String, delegate preference: DelegatePreference = .automatic,
                gpuProbe: GPUProbeMarker? = nil) throws {
        let created = try DelegateSelection.create(preference, marker: gpuProbe) { delegate -> OpaquePointer in
            var error = [CChar](repeating: 0, count: 2048)
            guard let handle = ts_hand_create(libraryPath, modelPath, delegate == .gpu ? Int32(TS_DELEGATE_GPU) : Int32(TS_DELEGATE_CPU), &error, error.count) else {
                throw NSError(domain: "HandTracking", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
            }
            guard delegate == .gpu else { return handle }
            // A GPU tracker can be created and still fail on its first frame, so prove it with one.
            var result = TSHandResult()
            let blank = [UInt8](repeating: 0, count: 64 * 64 * 4)
            let status = blank.withUnsafeBufferPointer { ts_hand_detect(handle, $0.baseAddress, 64, 64, 256, 0, &result, &error, error.count) }
            guard status == 0 else {
                ts_hand_close(handle)
                throw NSError(domain: "HandTracking", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
            }
            return handle
        }
        handle = created.tracker
        delegate = created.outcome
        if created.outcome.active == .gpu { lastTimestamp = 0 }
    }
    deinit { ts_hand_close(handle) }

    public func detect(bgra: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, time: Double) throws -> [TrackedHand] {
        var result = TSHandResult()
        var error = [CChar](repeating: 0, count: 2048)
        // MediaPipe's video mode needs strictly increasing timestamps in milliseconds.
        let timestamp = max(lastTimestamp + 1, Int64(time * 1000))
        lastTimestamp = timestamp
        let status = ts_hand_detect(handle, bgra, Int32(width), Int32(height), Int32(stride), timestamp, &result, &error, error.count)
        guard status == 0 else {
            throw NSError(domain: "HandTracking", code: Int(status), userInfo: [NSLocalizedDescriptionKey: String(cString: error)])
        }
        let hands = withUnsafeBytes(of: result.hands) { Array($0.bindMemory(to: TSHand.self).prefix(Int(result.count))) }
        return hands.map(Self.convert)
    }

    private static func convert(_ hand: TSHand) -> TrackedHand {
        let image = withUnsafeBytes(of: hand.image) { Array($0.bindMemory(to: TSJoint.self)) }
        let world = withUnsafeBytes(of: hand.world) { Array($0.bindMemory(to: TSJoint.self)) }
        var imageJoints: [String: Point] = [:], worldJoints: [String: Point3D] = [:]
        for i in 0..<21 {
            let p = image[i], w = world[i]
            if hand.has_image != 0, p.x.isFinite, p.y.isFinite, (-0.1...1.1).contains(p.x), (-0.1...1.1).contains(p.y) {
                imageJoints[TrackedHand.jointNames[i]] = Point(1 - Double(p.x), Double(p.y))
            }
            if hand.has_world != 0, w.x.isFinite, w.y.isFinite, w.z.isFinite {
                worldJoints[TrackedHand.jointNames[i]] = Point3D(Double(w.x), Double(w.y), Double(w.z))
            }
        }
        return TrackedHand(image: imageJoints, world: worldJoints, handedness: Handedness(rawValue: UInt8(truncatingIfNeeded: hand.handedness)) ?? .unknown)
    }
}

#if canImport(CoreVideo)
extension MediaPipeTracker {
    public func detect(pixelBuffer: CVPixelBuffer, time: Double) throws -> [TrackedHand] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let bytes = CVPixelBufferGetBaseAddress(pixelBuffer) else { return [] }
        return try detect(bgra: bytes.assumingMemoryBound(to: UInt8.self), width: CVPixelBufferGetWidth(pixelBuffer),
                          height: CVPixelBufferGetHeight(pixelBuffer), stride: CVPixelBufferGetBytesPerRow(pixelBuffer), time: time)
    }
}
#endif
