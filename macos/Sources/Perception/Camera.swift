#if canImport(AVFoundation) && canImport(CoreImage)
import AVFoundation
import CoreGraphics
import CoreImage
import Diagnostics
import Foundation

/// A camera frame with its preview image. The image is for display only; gestures
/// read `tracked`.
public struct CameraFrame {
    public let image: CGImage?
    public let tracked: HandFrame
}

/// Captures one AVFoundation camera and runs hand tracking on its capture queue.
public final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "tonystark.camera", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var handTracker: MediaPipeTracker?
    private var generation = 0
    private var lastFrame = 0.0
    private var deviceID = ""
    public var onFrame: ((CameraFrame) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onFailure: ((String) -> Void)?

    public override init() { super.init() }

    public static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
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

    private func configure(deviceID: String, token: Int) {
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        session.sessionPreset = .vga640x480
        do {
            guard let framework = Bundle.main.privateFrameworksURL,
                  let resources = Bundle.main.resourceURL else {
                throw NSError(domain: "HandTracking", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open the built Tony Stark.app bundle to load the 3D hand tracker."])
            }
            handTracker = try MediaPipeTracker(libraryPath: framework.appendingPathComponent("libmediapipe.dylib").path,
                                              modelPath: resources.appendingPathComponent("hand_landmarker.task").path)
            guard let device = Self.devices.first(where: { $0.uniqueID == deviceID }) else {
                throw NSError(domain: "Camera", code: 1, userInfo: [NSLocalizedDescriptionKey: "Selected camera is unavailable."])
            }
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
            session.commitConfiguration()
            session.startRunning()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.onStatus?("Camera ready · 3D hand tracking. Calibrate aiming, then hold one pointing finger to arm.")
            }
        } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.onFailure?(error.localizedDescription)
            }
        }
    }

    public func stop() {
        generation += 1
        queue.async { self.session.stopRunning(); self.handTracker = nil }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = MonotonicClock.now()
        guard now - lastFrame > 1.0 / 24, let pixel = CMSampleBufferGetImageBuffer(buffer) else { return }
        lastFrame = now
        var timing = FrameTiming(captured: now)
        let hands: [TrackedHand]
        timing.inferenceStarted = MonotonicClock.now()
        do {
            hands = try handTracker?.detect(pixelBuffer: pixel, time: now) ?? []
        } catch {
            DispatchQueue.main.async { [weak self] in self?.onFailure?("3D hand tracking failed: \(error.localizedDescription)") }
            return
        }
        timing.inferenceFinished = MonotonicClock.now()
        let ci = CIImage(cvPixelBuffer: pixel)
        let image = context.createCGImage(ci, from: ci.extent)
        let frame = CameraFrame(image: image, tracked: HandFrame(
            source: deviceID, time: now, aspectRatio: Double(CVPixelBufferGetWidth(pixel)) / Double(max(1, CVPixelBufferGetHeight(pixel))),
            hands: hands, timing: timing))
        DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
    }
}
#endif
