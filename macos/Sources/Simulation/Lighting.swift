import Foundation
import Perception

/// The light a hand is seen in, and what it does to the tracker. The effects are assumptions about what
/// MediaPipe and a webcam do in poor light (see Benchmarks/README.md); the statistics are what a camera layer measuring
/// the frame would report, and they are the same numbers the app's lighting monitor reads.
public struct LightingCondition: Equatable {
    public var name: String
    /// Mean luma on the hand and over the room.
    public var handLuma: Double
    public var roomLuma: Double
    public var clipped: Double
    public var banding: Double
    /// Multipliers on the tracker's error and failure rates.
    public var jitterScale: Double
    public var dropScale: Double
    public var missScale: Double
    public var flickerScale: Double
    /// A webcam lengthens its exposure in the dark and delivers fewer frames.
    public var maxFPS: Double?
    public var extraLatencyMs: Double

    public static let office = LightingCondition(name: "office", handLuma: 0.55, roomLuma: 0.5, clipped: 0.01, banding: 0.01,
                                                 jitterScale: 1, dropScale: 1, missScale: 1, flickerScale: 1, maxFPS: nil, extraLatencyMs: 0)
    public static let dim = LightingCondition(name: "dim", handLuma: 0.17, roomLuma: 0.14, clipped: 0, banding: 0.01,
                                              jitterScale: 1.8, dropScale: 2, missScale: 4, flickerScale: 2.5, maxFPS: 25, extraLatencyMs: 8)
    public static let veryDim = LightingCondition(name: "very-dim", handLuma: 0.09, roomLuma: 0.07, clipped: 0, banding: 0.02,
                                                  jitterScale: 3, dropScale: 4, missScale: 10, flickerScale: 4, maxFPS: 15, extraLatencyMs: 15)
    public static let backlit = LightingCondition(name: "backlit", handLuma: 0.2, roomLuma: 0.62, clipped: 0.22, banding: 0.01,
                                                  jitterScale: 1.6, dropScale: 1.5, missScale: 6, flickerScale: 3, maxFPS: nil, extraLatencyMs: 0)
    public static let harsh = LightingCondition(name: "harsh", handLuma: 0.93, roomLuma: 0.75, clipped: 0.3, banding: 0.01,
                                                jitterScale: 1.3, dropScale: 1, missScale: 3, flickerScale: 2, maxFPS: nil, extraLatencyMs: 0)
    public static let flickering = LightingCondition(name: "flicker", handLuma: 0.5, roomLuma: 0.45, clipped: 0.02, banding: 0.09,
                                                     jitterScale: 1.4, dropScale: 2, missScale: 2, flickerScale: 3, maxFPS: nil, extraLatencyMs: 0)

    public static let all: [LightingCondition] = [.office, .dim, .veryDim, .backlit, .harsh, .flickering]

    func apply(to noise: NoiseModel) -> NoiseModel {
        var out = noise
        out.landmarkJitterPixels *= jitterScale; out.worldJitterMeters *= jitterScale
        out.dropRate = min(0.5, out.dropRate * dropScale); out.missRate = min(0.5, out.missRate * missScale)
        out.flickerRate *= flickerScale
        return out
    }

    func stats(random: inout SeededRandom) -> LightStats {
        func noisy(_ v: Double, _ s: Double) -> Double { max(0, min(1, v + s * random.gaussian())) }
        return LightStats(meanLuma: noisy(roomLuma, 0.015), handLuma: noisy(handLuma, 0.02), clipped: noisy(clipped, 0.01),
                          crushed: noisy(max(0, (0.2 - roomLuma) * 3), 0.02), banding: max(0, banding + 0.008 * random.gaussian()))
    }
}

/// A shake of the hand. It moves where the camera sees the hand, not where the person means it to be.
public struct TremorModel: Equatable {
    public var frequency: Double
    /// Peak displacement of the hand, in millimetres.
    public var amplitudeMM: Double
    public init(frequency: Double, amplitudeMM: Double) { self.frequency = frequency; self.amplitudeMM = amplitudeMM }
    public static let mild = TremorModel(frequency: 7, amplitudeMM: 1.2)
    public static let strong = TremorModel(frequency: 5, amplitudeMM: 3.5)
}

struct TremorSignal {
    private let model: TremorModel?
    private var phase: Double
    private let direction: Double
    private var frequencyDrift: OrnsteinUhlenbeck
    private var amplitudeWander: OrnsteinUhlenbeck

    init(model: TremorModel?, random: inout SeededRandom) {
        self.model = model
        phase = random.uniform(0, 2 * .pi)
        direction = random.uniform(0, .pi)
        frequencyDrift = OrnsteinUhlenbeck(sigma: 0.5, tau: 3, random: &random)
        amplitudeWander = OrnsteinUhlenbeck(sigma: 0.2, tau: 2, random: &random)
    }

    mutating func advance(by dt: Double, random: inout SeededRandom) {
        guard let model else { return }
        frequencyDrift.advance(by: dt, random: &random); amplitudeWander.advance(by: dt, random: &random)
        phase += 2 * .pi * max(2, model.frequency + frequencyDrift.value) * dt
    }

    /// The shake in image coordinates at the hand's distance from the camera.
    func offset(distance: Double, camera: SimulatedCamera) -> Point {
        guard let model else { return Point(0, 0) }
        let meters = model.amplitudeMM / 1000 * sin(phase) * max(0.2, 1 + amplitudeWander.value)
        let scale = camera.focal / distance
        return Point(meters * cos(direction) * scale, meters * sin(direction) * scale * camera.aspectRatio)
    }
}
