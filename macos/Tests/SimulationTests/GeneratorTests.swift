import XCTest
import Gestures
import Perception
@testable import Simulation

final class GeneratorTests: XCTestCase {
    private func classify(_ hand: TrackedHand) -> Pose? {
        SpatialHandGeometry(image: hand.image, world: hand.world).sample()?.pose
    }

    private func clean(_ blend: HandPoseBlend, scale: Double = 1, handedness: Handedness = .right, distance: Double = 0.5,
                       roll: Double = 0, yaw: Double = 0.15, pitch: Double = 0) -> TrackedHand {
        let shape = HandShape(scale: scale, handedness: handedness)
        let points = HandModel.rotated(HandModel.landmarks(blend, shape: shape), roll: roll, yaw: yaw, pitch: pitch)
        return HandModel.project(points, anchor: Point(0.5, 0.5), distance: distance, camera: SimulatedCamera(), handedness: handedness)
    }

    func testEveryNamedPoseClassifiesAsItself() {
        let poses: [(HandPoseBlend, Pose)] = [(.palm, .palm), (.point, .point), (.twoFingers, .twoFingers), (.fist, .fist),
                                              (.pinch, .pinch), (.relaxed, .other)]
        for (blend, expected) in poses {
            for scale in [0.8, 1.0, 1.2] {
                for handedness in [Handedness.left, .right] {
                    for distance in [0.35, 0.5, 0.9] {
                        for (roll, yaw, pitch) in [(0.0, 0.15, 0.0), (0.12, -0.1, 0.1), (-0.1, 0.25, -0.1)] {
                            let hand = clean(blend, scale: scale, handedness: handedness, distance: distance, roll: roll, yaw: yaw, pitch: pitch)
                            XCTAssertEqual(hand.image.count, 21); XCTAssertEqual(hand.world.count, 21)
                            XCTAssertEqual(classify(hand), expected, "\(expected) scale \(scale) \(handedness) at \(distance) m")
                        }
                    }
                }
            }
        }
    }

    func testPartialCurlsLandBetweenGestures() {
        let halfway = HandPoseBlend.palm.mixed(with: .fist, 0.6)
        XCTAssertEqual(classify(clean(halfway)), .other, "a hand part way between palm and fist is not a gesture")
    }

    func testWorldLandmarksKeepHandSize() {
        let hand = clean(.palm, scale: 1)
        let size = hand.world["wrist"]!.distance(to: hand.world["middleMCP"]!)
        XCTAssertEqual(size, 0.0942, accuracy: 0.002)
    }

    func testSameSeedGivesIdenticalStreamsAndDifferentSeedsDiffer() {
        let spec = ScenarioSpec.sweepMedium, profile = SensorProfile.standard[0]
        let a = BenchRunner.run(spec, profile: profile, seed: 7), b = BenchRunner.run(spec, profile: profile, seed: 7)
        let c = BenchRunner.run(spec, profile: profile, seed: 8)
        XCTAssertEqual(a.stream.frames.map(\.frame), b.stream.frames.map(\.frame))
        XCTAssertEqual(a.commands, b.commands)
        XCTAssertNotEqual(a.stream.frames.map(\.frame), c.stream.frames.map(\.frame))
    }

    func testNoiseMatchesItsConfiguration() {
        var profile = SensorProfile.ideal
        profile.noise = NoiseModel(landmarkJitterPixels: 1.0, worldJitterMeters: 0.004, commonModeFraction: 0, driftSigma: 0,
                                   dropRate: 0, missRate: 0, flickerRate: 0)
        var hand = HandTimeline(pose: .point, center: Point(0.5, 0.5))
        hand.hold(40)
        let scenario = Scenario(name: "still", kind: .positive, hands: [hand], expected: [])
        let stream = StreamGenerator.generate(scenario, profile: profile, seed: 3)
        let xs = stream.frames.compactMap { $0.frame.hands.first?.image["indexTip"]?.x }
        let mean = xs.reduce(0, +) / Double(xs.count)
        let sigma = sqrt(xs.map { pow($0 - mean, 2) }.reduce(0, +) / Double(xs.count))
        XCTAssertEqual(sigma * 640, 1.0, accuracy: 0.1, "per-landmark jitter in 640-pixel units")
        let zs = stream.frames.compactMap { $0.frame.hands.first?.world["indexTip"]?.z }
        let zMean = zs.reduce(0, +) / Double(zs.count)
        XCTAssertEqual(sqrt(zs.map { pow($0 - zMean, 2) }.reduce(0, +) / Double(zs.count)), 0.004, accuracy: 0.0004)
    }

    func testDropsMissesIntervalsAndLatencyFollowTheProfile() {
        var profile = SensorProfile(name: "test", fps: 25...60, intervalJitter: 0.05, latencyMs: 30, latencyJitterMs: 5,
                                    noise: NoiseModel(dropRate: 0.1, missRate: 0.05, flickerRate: 0))
        profile.fpsPeriod = 6
        var hand = HandTimeline(pose: .palm, center: Point(0.5, 0.5))
        hand.hold(60)
        let stream = StreamGenerator.generate(Scenario(name: "still", kind: .positive, hands: [hand], expected: []), profile: profile, seed: 11)
        let frames = stream.frames
        let intervals = zip(frames, frames.dropFirst()).map { $1.frame.time - $0.frame.time }
        XCTAssertGreaterThan(intervals.min()!, 1.0 / 60 * 0.4)
        XCTAssertGreaterThan(intervals.filter { $0 > 1.0 / 25 * 1.5 }.count, 0, "dropped frames leave gaps")
        let rate = Double(frames.count) / 60
        XCTAssertTrue((25...60).contains(rate * 1.0) || rate > 20, "frame rate \(rate)")
        let empty = Double(frames.filter { $0.frame.hands.isEmpty }.count) / Double(frames.count)
        XCTAssertEqual(empty, 0.05, accuracy: 0.02)
        for delivered in frames { XCTAssertGreaterThanOrEqual(delivered.wall - delivered.frame.time, 0.03 - 1e-9) }
        XCTAssertEqual(frames.map(\.wall), frames.map(\.wall).sorted(), "frames arrive in order")
    }

    func testStreamsRoundTripThroughRecordingFiles() throws {
        let run = BenchRunner.run(ScenarioSpec.palmClick, profile: .ideal, seed: 1)
        let recording = LandmarkRecording(frames: run.stream.frames.map(\.frame))
        let decoded = try LandmarkRecording(decoding: recording.encoded())
        XCTAssertEqual(decoded.frames.count, recording.frames.count)
        XCTAssertEqual(decoded.frames[0].hands[0].world.count, 21)
    }
}
