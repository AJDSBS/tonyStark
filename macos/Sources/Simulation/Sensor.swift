import Foundation
import Perception

/// How wrong the tracker is. Every term is something MediaPipe does on real video; the
/// values are assumptions until they are fitted to recordings (see Benchmarks/README.md).
public struct NoiseModel: Equatable {
    /// Standard deviation of per-landmark image error, in pixels of a 640 × 480 frame.
    public var landmarkJitterPixels: Double
    /// Standard deviation of per-landmark world error, in meters.
    public var worldJitterMeters: Double
    /// Share of the image jitter variance that moves the whole hand together.
    public var commonModeFraction: Double
    /// Slow wander of the whole hand's image position, as a fraction of image width, and its time constant.
    public var driftSigma: Double
    public var driftTau: Double
    /// Chance a frame never arrives.
    public var dropRate: Double
    /// Chance the tracker returns no hands for a frame that was delivered.
    public var missRate: Double
    /// Pose misclassification events per second; each corrupts one finger for 1 or 2 frames.
    public var flickerRate: Double

    public init(landmarkJitterPixels: Double = 0.6, worldJitterMeters: Double = 0.003, commonModeFraction: Double = 0.5,
                driftSigma: Double = 0.0008, driftTau: Double = 4, dropRate: Double = 0.01,
                missRate: Double = 0.002, flickerRate: Double = 0.15) {
        self.landmarkJitterPixels = landmarkJitterPixels; self.worldJitterMeters = worldJitterMeters
        self.commonModeFraction = commonModeFraction; self.driftSigma = driftSigma; self.driftTau = driftTau
        self.dropRate = dropRate; self.missRate = missRate; self.flickerRate = flickerRate
    }

    public static let none = NoiseModel(landmarkJitterPixels: 0, worldJitterMeters: 0, commonModeFraction: 0,
                                        driftSigma: 0, driftTau: 1, dropRate: 0, missRate: 0, flickerRate: 0)
    public static let typical = NoiseModel()
    public static let noisy = NoiseModel(landmarkJitterPixels: 1.2, worldJitterMeters: 0.005, driftSigma: 0.0015,
                                         dropRate: 0.03, missRate: 0.006, flickerRate: 0.3)
}

/// One camera, tracker and display as the pipeline sees them.
public struct SensorProfile: Equatable {
    public var name: String
    /// The camera delivers between these frame rates, drifting slowly the way auto-exposure does.
    public var fps: ClosedRange<Double>
    public var fpsPeriod: Double
    /// Standard deviation of the frame interval as a fraction of its mean.
    public var intervalJitter: Double
    /// Capture to hand-frame-delivered latency (inference and hand-off), excluding exposure.
    public var latencyMs: Double
    public var latencyJitterMs: Double
    public var handScale: Double
    /// Meters from the camera to the palm.
    public var distance: Double
    public var handedness: Handedness
    public var camera: SimulatedCamera
    public var noise: NoiseModel
    /// Refresh rate of the display that shows the cursor.
    public var displayHz: Double

    public init(name: String, fps: ClosedRange<Double>, fpsPeriod: Double = 7, intervalJitter: Double = 0.05,
                latencyMs: Double, latencyJitterMs: Double = 3, handScale: Double = 1, distance: Double = 0.5,
                handedness: Handedness = .right, camera: SimulatedCamera = SimulatedCamera(),
                noise: NoiseModel = .typical, displayHz: Double = 60) {
        self.name = name; self.fps = fps; self.fpsPeriod = fpsPeriod; self.intervalJitter = intervalJitter
        self.latencyMs = latencyMs; self.latencyJitterMs = latencyJitterMs; self.handScale = handScale
        self.distance = distance; self.handedness = handedness; self.camera = camera; self.noise = noise
        self.displayHz = displayHz
    }

    /// The profiles the scorecard sweeps: a slow webcam in poor light, a typical laptop camera,
    /// and faster cameras, with different hand sizes, sides and distances.
    public static let standard: [SensorProfile] = [
        SensorProfile(name: "25fps-slow", fps: 25...25, latencyMs: 30, handScale: 1.0, distance: 0.5, handedness: .right, displayHz: 60),
        SensorProfile(name: "25-60fps-variable", fps: 25...60, latencyMs: 25, handScale: 0.85, distance: 0.7, handedness: .left, displayHz: 60),
        SensorProfile(name: "45fps", fps: 45...45, latencyMs: 20, handScale: 1.15, distance: 0.4, handedness: .right, displayHz: 120),
        SensorProfile(name: "60fps-fast", fps: 60...60, latencyMs: 15, handScale: 1.0, distance: 0.6, handedness: .left, displayHz: 120)
    ]

    /// Perfect tracker at 30 fps with no latency, for checking the generator itself.
    public static let ideal = SensorProfile(name: "ideal", fps: 30...30, intervalJitter: 0, latencyMs: 0, latencyJitterMs: 0,
                                            noise: .none, displayHz: 60)
}

/// A frame the pipeline receives, with the time it arrives.
public struct DeliveredFrame {
    public let frame: HandFrame
    /// When the frame reaches Gestures, in the same clock as `frame.time`.
    public let wall: Double
}

public struct SyntheticStream {
    public let frames: [DeliveredFrame]
    /// Frame times are this plus scenario time.
    public let epoch: Double
    /// Where the first hand's index fingertip is in the image at a scenario time, with no
    /// sensor error. This is what the user is physically doing.
    public let truthAim: (Double) -> Point?
}

public enum StreamGenerator {
    public static let epoch = 1.0
    static let referenceWidth = 640.0, referenceHeight = 480.0

    public static func generate(_ scenario: Scenario, profile: SensorProfile, seed: UInt64) -> SyntheticStream {
        let root = SeededRandom(seed: seed)
        var timing = root.forked("timing"), jitter = root.forked("jitter"), events = root.forked("events")
        var pose = root.forked("pose"), latencyRandom = root.forked("latency")
        let noise = profile.noise
        let camera = profile.camera
        let shape = HandShape(scale: profile.handScale, handedness: profile.handedness)
        var tilt = root.forked("tilt")
        let orientations = scenario.hands.map { _ in
            (roll: tilt.gaussian() * 0.05, yaw: 0.15 + tilt.gaussian() * 0.06, pitch: tilt.gaussian() * 0.05)
        }
        var driftX = scenario.hands.map { _ in OrnsteinUhlenbeck(sigma: noise.driftSigma, tau: noise.driftTau, random: &events) }
        var driftY = scenario.hands.map { _ in OrnsteinUhlenbeck(sigma: noise.driftSigma, tau: noise.driftTau, random: &events) }
        let phase = timing.uniform(0, 2 * .pi)

        func hand(_ index: Int, at t: Double, blend: HandPoseBlend, center: Point) -> TrackedHand {
            let timeline = scenario.hands[index]
            let o = orientations[index]
            let handShape = timeline.shape ?? shape
            let points = HandModel.rotated(HandModel.landmarks(blend, shape: handShape), roll: o.roll, yaw: o.yaw, pitch: o.pitch)
            return HandModel.project(points, anchor: center, distance: profile.distance, camera: camera, handedness: handShape.handedness)
        }

        let truth: (Double) -> Point? = { t in
            guard let timeline = scenario.hands.first, timeline.isPresent(at: t) else { return nil }
            return hand(0, at: t, blend: timeline.pose.value(at: t), center: timeline.center.value(at: t)).image["indexTip"]
        }

        var delivered: [DeliveredFrame] = []
        var flickerFrames = 0
        var flickerFinger = 0
        var flickerHand = 0
        var lastWall = 0.0
        var t = 0.0
        while t < scenario.duration {
            let rate = profile.fps.lowerBound + (profile.fps.upperBound - profile.fps.lowerBound) *
                (0.5 + 0.5 * sin(2 * .pi * t / profile.fpsPeriod + phase))
            let interval = (1 / rate) * min(1.8, max(0.5, 1 + profile.intervalJitter * timing.gaussian()))
            defer { t += interval }
            for i in driftX.indices { driftX[i].advance(by: interval, random: &events); driftY[i].advance(by: interval, random: &events) }
            if flickerFrames == 0, events.chance(noise.flickerRate * interval) {
                flickerFrames = events.int(1...2); flickerFinger = events.int(1...4); flickerHand = events.int(0...max(0, scenario.hands.count - 1))
            }
            let flickering = flickerFrames > 0
            if flickering { flickerFrames -= 1 }
            if events.chance(noise.dropRate) { continue }
            var hands: [TrackedHand] = []
            if !events.chance(noise.missRate) {
                for (i, timeline) in scenario.hands.enumerated() where timeline.isPresent(at: t) {
                    var blend = timeline.pose.value(at: t)
                    if flickering, i == flickerHand {
                        var digits = blend.digits
                        digits[flickerFinger] = digits[flickerFinger] < 0.5 ? 0.9 : 0.05
                        blend = HandPoseBlend(thumb: digits[0], index: digits[1], middle: digits[2], ring: digits[3], little: digits[4], pinch: blend.pinch)
                    }
                    let common = sqrt(noise.commonModeFraction), own = sqrt(1 - noise.commonModeFraction)
                    let sx = noise.landmarkJitterPixels / referenceWidth, sy = noise.landmarkJitterPixels / referenceHeight
                    let commonX = common * sx * jitter.gaussian(), commonY = common * sy * jitter.gaussian()
                    let c = timeline.center.value(at: t)
                    var tracked = hand(i, at: t, blend: blend, center: Point(c.x + driftX[i].value + commonX, c.y + driftY[i].value + commonY))
                    var image = tracked.image, world = tracked.world
                    for name in TrackedHand.jointNames {
                        if let p = image[name] { image[name] = Point(p.x + own * sx * jitter.gaussian(), p.y + own * sy * jitter.gaussian()) }
                        if let w = world[name] {
                            let s = noise.worldJitterMeters
                            world[name] = Point3D(w.x + s * jitter.gaussian(), w.y + s * jitter.gaussian(), w.z + s * jitter.gaussian())
                        }
                    }
                    tracked = TrackedHand(image: image, world: world, handedness: tracked.handedness)
                    hands.append(tracked)
                }
                if hands.count == 2, pose.chance(0.1) { hands.swapAt(0, 1) }
            }
            let capture = epoch + t
            let latency = max(0, profile.latencyMs + abs(latencyRandom.gaussian()) * profile.latencyJitterMs) / 1000
            let wall = max(lastWall, capture + latency)
            lastWall = wall
            delivered.append(DeliveredFrame(frame: HandFrame(source: "sim", time: capture, aspectRatio: camera.aspectRatio, hands: hands), wall: wall))
        }
        return SyntheticStream(frames: delivered, epoch: epoch, truthAim: truth)
    }
}
