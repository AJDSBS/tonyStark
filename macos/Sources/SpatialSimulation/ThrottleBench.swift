import Foundation
import Perception
import Simulation

/// A discrete-event model of the camera's latest-frame worker, to show what running the face tracker on the same
/// worker costs the hand result. Frames arrive at the camera rate; the worker runs hand inference on the newest one;
/// a frame that arrives while it is busy replaces the one waiting. Policies differ in when the face model runs.
/// Inference durations are inputs: the defaults are the ratio measured for the two MediaPipe models on one CPU
/// (see Benchmarks/README.md), scaled to a plausible Apple Silicon hand time, not measurements on a Mac.
public enum FaceSchedulingPolicy: String, CaseIterable {
    /// No face tracking: the reference.
    case none
    /// Face on every frame, before the hand result is handed on.
    case everyFrameBeforeDelivery
    /// Face on every frame, after the hand result.
    case everyFrameAfterDelivery
    /// `SecondaryWorkThrottle`: at most 12 Hz, after the hand result, never while a newer frame waits unless starved.
    case throttled
}

public struct ThrottleProfile {
    public var name: String
    public var fps: Double
    public var handMs: Double
    public var faceMs: Double

    public static let standard = [
        ThrottleProfile(name: "30fps", fps: 30, handMs: 9, faceMs: 6),
        ThrottleProfile(name: "60fps", fps: 60, handMs: 9, faceMs: 6),
        ThrottleProfile(name: "60fps-slow-cpu", fps: 60, handMs: 13, faceMs: 9)
    ]
}

public struct ThrottleResult {
    public var policy: FaceSchedulingPolicy
    public var profile: String
    /// Capture to hand result, milliseconds.
    public var latencies: [Double]
    public var faceRate: Double
    public var handRate: Double
}

public enum ThrottleBench {
    public static func run(_ policy: FaceSchedulingPolicy, profile: ThrottleProfile, seconds: Double = 60, seed: UInt64) -> ThrottleResult {
        var random = SeededRandom(seed: seed)
        var throttle = SecondaryWorkThrottle()
        var arrivals: [Double] = []
        var t = 0.0
        while t < seconds {
            arrivals.append(t)
            t += (1 / profile.fps) * max(0.5, 1 + 0.05 * random.gaussian())
        }
        func duration(_ ms: Double) -> Double { max(0.2, ms * (1 + 0.15 * random.gaussian())) / 1000 }
        var busyUntil = 0.0
        var next = 0
        var latencies: [Double] = []
        var faces = 0
        while next < arrivals.count {
            var index = next
            while index + 1 < arrivals.count, arrivals[index + 1] <= busyUntil { index += 1 }
            let capture = arrivals[index]
            var clock = max(busyUntil, capture)
            next = index + 1
            let runFaceFirst = policy == .everyFrameBeforeDelivery
            if runFaceFirst { clock += duration(profile.faceMs); faces += 1 }
            clock += duration(profile.handMs)
            latencies.append((clock - capture) * 1000)
            let waiting = next < arrivals.count && arrivals[next] <= clock
            switch policy {
            case .everyFrameAfterDelivery:
                clock += duration(profile.faceMs); faces += 1
            case .throttled:
                if throttle.shouldRun(at: clock, newerFrameWaiting: waiting) { clock += duration(profile.faceMs); faces += 1 }
            case .none, .everyFrameBeforeDelivery:
                break
            }
            busyUntil = clock
        }
        return ThrottleResult(policy: policy, profile: profile.name, latencies: latencies, faceRate: Double(faces) / seconds,
                              handRate: Double(latencies.count) / seconds)
    }
}
