#if canImport(AVFoundation) && canImport(CoreImage)
import AVFoundation
import CoreGraphics
import CoreImage
import Diagnostics
import Foundation
import os

/// A camera frame with its preview image. The image is for display only; gestures
/// read `tracked`. It is nil on frames that skipped the preview to save time.
public struct CameraFrame {
    public let image: CGImage?
    public let tracked: HandFrame
}

/// Captures one AVFoundation camera and runs hand tracking off the main thread.
///
/// Three stages are decoupled so that none can queue work behind a slower one. The capture queue only
/// stamps and hands over the newest buffer. A worker runs inference on the newest buffer only and drops
/// the rest. Another delivers the newest result to the main thread. Latency therefore stays at one frame
/// of inference however slow the tracker or the main thread gets.
public final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private struct Pending {
        let pixels: CVPixelBuffer
        let captured: Double
    }

    private static let log = Logger(subsystem: "tech.studyd.tonystark", category: "tracker")
    private static let gpuProbe = GPUProbeMarker(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TonyStark/gpu-probe"))
    private let queue = DispatchQueue(label: "tonystark.camera", qos: .userInitiated)
    private let inferenceQueue = DispatchQueue(label: "tonystark.inference", qos: .userInteractive)
    private let session = AVCaptureSession()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var handTracker: MediaPipeTracker?
    private var device: AVCaptureDevice?
    private var generation = 0
    private var lastAccepted = 0.0
    private var lastPreview = 0.0
    private var lastLight: LightStats?
    private var framesSinceLight = 4  // the first frame is measured: 4 + 1 reaches the threshold of 5
    private var deviceID = ""
    private let settings = NSLock()
    private var quality = CaptureQuality(resolution: .vga, maxFPS: 30, level: 0)
    private var inference: LatestFrameWorker<Pending>!
    private var delivery: LatestFrameWorker<CameraFrame>!
    public var onFrame: ((CameraFrame) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onFailure: ((String) -> Void)?
    /// Which delegate runs the hand model, once the tracker has loaded.
    public private(set) var trackerDelegate: DelegateOutcome?
    /// Face tracking, when the bundle has `face_landmarker.task`: it runs on the inference queue after each hand
    /// result has been handed on, at most at `faceThrottle`'s rate and never while a newer frame waits.
    private var faceTracker: FaceLandmarkTracker?
    private var faceThrottle = SecondaryWorkThrottle()
    private var faceEstimator: FaceGeometryEstimator?
    /// Whether a face is in view, for anything that should pause without one.
    public let facePresence = FacePresenceFilter()
    /// Every face result, on the inference queue: eye positions in millimetres, or nil when no face was found.
    public var onFace: ((FaceEstimate?) -> Void)?

    public override init() {
        super.init()
        inference = LatestFrameWorker<Pending>(queue: inferenceQueue) { [weak self] in self?.infer($0) }
        delivery = LatestFrameWorker<CameraFrame>(queue: .main) { [weak self] in self?.onFrame?($0) }
    }

    public static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    /// Frames dropped because a newer one arrived before the previous finished, and frames processed.
    public var throughput: (inference: FrameCounts, delivery: FrameCounts) { (inference.counts, delivery.counts) }

    /// Applies a resolution and frame-rate budget now, on the running session if there is one.
    public func setQuality(_ next: CaptureQuality) {
        settings.lock()
        let changed = next != quality
        quality = next
        settings.unlock()
        guard changed else { return }
        queue.async { [weak self] in self?.applyQuality() }
    }

    public func start(deviceID: String) {
        self.deviceID = deviceID
        generation += 1
        let token = generation
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                guard allowed else {
                    self.onFailure?("Camera access is off. Enable Tony Stark in System Settings → Privacy & Security → Camera, then return here and start the camera.")
                    return
                }
                self.queue.async { self.configure(deviceID: deviceID, token: token) }
            }
        }
    }

    private var currentQuality: CaptureQuality {
        settings.lock(); defer { settings.unlock() }
        return quality
    }

    private func configure(deviceID: String, token: Int) {
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        do {
            guard let framework = Bundle.main.privateFrameworksURL,
                  let resources = Bundle.main.resourceURL else {
                throw NSError(domain: "HandTracking", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open the built Tony Stark.app bundle to load the 3D hand tracker."])
            }
            let tracker = try MediaPipeTracker(libraryPath: framework.appendingPathComponent("libmediapipe.dylib").path,
                                              modelPath: resources.appendingPathComponent("hand_landmarker.task").path,
                                              delegate: .fromEnvironment(), gpuProbe: Self.gpuProbe)
            handTracker = tracker
            trackerDelegate = tracker.delegate
            let faceModel = resources.appendingPathComponent("face_landmarker.task")
            if FileManager.default.fileExists(atPath: faceModel.path) {
                do {
                    faceTracker = try FaceLandmarkTracker(libraryPath: framework.appendingPathComponent("libmediapipe.dylib").path,
                                                          modelPath: faceModel.path, delegate: .cpu)
                } catch {
                    Self.log.error("face tracker unavailable: \(error.localizedDescription, privacy: .public)")
                }
            }
            Self.log.info("hand tracker running on \(tracker.delegate.summary, privacy: .public)")
            guard let device = Self.devices.first(where: { $0.uniqueID == deviceID }) else {
                throw NSError(domain: "Camera", code: 1, userInfo: [NSLocalizedDescriptionKey: "Selected camera is unavailable."])
            }
            self.device = device
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddInput(input), session.canAddOutput(output) else {
                throw NSError(domain: "Camera", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not configure the camera."])
            }
            session.addInput(input); session.addOutput(output)
            // Keep the capture in sensor coordinates. Preview and landmarks both mirror once.
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            applyPreset()
            session.commitConfiguration()
            applyFrameRate()
            session.startRunning()
            let backend = tracker.delegate.summary
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.onStatus?("Camera ready · 3D hand tracking on \(backend). Calibrate aiming, then hold one pointing finger to arm.")
            }
        } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.onFailure?(error.localizedDescription)
            }
        }
    }

    /// Chooses the capture preset for the current quality, falling back to 640 × 480 when a camera lacks 720p.
    private func applyPreset() {
        let wanted: AVCaptureSession.Preset = currentQuality.resolution == .hd720 ? .hd1280x720 : .vga640x480
        session.sessionPreset = session.canSetSessionPreset(wanted) ? wanted : .vga640x480
    }

    /// Asks the camera itself to deliver no more than the budgeted frame rate, which saves power as well as inference.
    private func applyFrameRate() {
        guard let device else { return }
        let fps = currentQuality.maxFPS
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard let best = ranges.map(\.maxFrameRate).max(), best > 0 else { return }
        let target = min(fps, best)
        guard (try? device.lockForConfiguration()) != nil else { return }
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(target.rounded()))
        device.unlockForConfiguration()
    }

    private func applyQuality() {
        guard session.isRunning else { return }
        session.beginConfiguration()
        applyPreset()
        session.commitConfiguration()
        applyFrameRate()
    }

    public func stop() {
        generation += 1
        inference.discardPending(); delivery.discardPending()
        queue.async { self.session.stopRunning(); self.handTracker = nil; self.faceTracker = nil; self.device = nil }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = MonotonicClock.now()
        guard now - lastAccepted >= 1.0 / currentQuality.maxFPS - 0.002, let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        lastAccepted = now
        // The buffer's own timestamp is when the camera captured it, which is earlier than now by the
        // camera and driver delay. Look-ahead needs that delay, so use it when it is plausible.
        let stamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
        let captured = stamp.isFinite && now - stamp >= 0 && now - stamp < 0.3 ? stamp : now
        inference.submit(Pending(pixels: pixels, captured: captured))
    }

    private func infer(_ frame: Pending) {
        guard let tracker = handTracker else { return }
        var timing = FrameTiming(captured: frame.captured)
        timing.inferenceStarted = MonotonicClock.now()
        let hands: [TrackedHand]
        do {
            hands = try tracker.detect(pixelBuffer: frame.pixels, time: frame.captured)
        } catch {
            DispatchQueue.main.async { [weak self] in self?.onFailure?("3D hand tracking failed: \(error.localizedDescription)") }
            return
        }
        timing.inferenceFinished = MonotonicClock.now()
        let image = timing.inferenceFinished! - lastPreview >= 1.0 / 20 ? previewImage(frame.pixels) : nil
        if image != nil { lastPreview = timing.inferenceFinished! }
        let width = CVPixelBufferGetWidth(frame.pixels), height = CVPixelBufferGetHeight(frame.pixels)
        delivery.submit(CameraFrame(image: image, tracked: HandFrame(
            source: deviceID, time: frame.captured, aspectRatio: Double(width) / Double(max(1, height)),
            hands: hands, timing: timing, light: measureLight(frame.pixels, hands: hands))))
        trackFace(frame, width: Double(width), height: Double(height))
    }

    private func trackFace(_ frame: Pending, width: Double, height: Double) {
        guard let faceTracker, faceThrottle.shouldRun(at: MonotonicClock.now(), newerFrameWaiting: inference.hasPending) else { return }
        if faceEstimator.map({ $0.intrinsics.width != width || $0.intrinsics.height != height }) ?? true {
            faceEstimator = FaceGeometryEstimator(intrinsics: .assumed(width: width, height: height))
        }
        let face = (try? faceTracker.detect(pixelBuffer: frame.pixels, time: frame.captured))?.first
        let estimate = face.flatMap { faceEstimator?.estimate($0, at: frame.captured) }
        facePresence.record(estimate, at: frame.captured)
        onFace?(estimate)
    }

    /// How the picture is lit, measured on a 64-point grid every fifth frame (the light does not change faster than
    /// that) and repeated in between, so it costs microseconds.
    private func measureLight(_ pixels: CVPixelBuffer, hands: [TrackedHand]) -> LightStats? {
        framesSinceLight += 1
        guard framesSinceLight >= 5 else { return lastLight }
        framesSinceLight = 0
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else { return lastLight }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return lastLight }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), stride = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let points = hands.flatMap { $0.image.values }
        let roi = points.isEmpty ? nil : (x0: points.map(\.x).min()!, y0: points.map(\.y).min()!, x1: points.map(\.x).max()!, y1: points.map(\.y).max()!)
        lastLight = LumaAnalyzer.analyze(width: width, height: height, roi: roi) { x, y in
            let p = bytes + y * stride + x * 4
            return (0.114 * Double(p[0]) + 0.587 * Double(p[1]) + 0.299 * Double(p[2])) / 255
        }
        return lastLight
    }

    /// A 480-pixel-wide copy for the setup window, so a 720p capture costs the preview no more than 480p does.
    private func previewImage(_ pixels: CVPixelBuffer) -> CGImage? {
        var ci = CIImage(cvPixelBuffer: pixels)
        let scale = min(1, 480 / ci.extent.width)
        if scale < 1 { ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
        return context.createCGImage(ci, from: ci.extent)
    }
}
#endif
