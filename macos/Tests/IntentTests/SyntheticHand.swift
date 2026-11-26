import Foundation
import Gestures
import Perception

/// Builds tracker output for a hand in a named pose, so tests can script a session.
enum SyntheticHand {
    /// Metric world landmarks that classify as `pose`.
    static func world(_ pose: Pose) -> [String: Point3D] {
        var joints = ["wrist": Point3D(0, 0, 0), "thumbTip": Point3D(-0.055, 0.035, 0.02)]
        let open: Set<String>
        switch pose {
        case .palm: open = ["index", "middle", "ring", "little"]
        case .point: open = ["index"]
        case .twoFingers: open = ["index", "middle"]
        default: open = []
        }
        for (i, finger) in ["index", "middle", "ring", "little"].enumerated() {
            let x = Double(i - 1) * 0.02
            joints[finger + "MCP"] = Point3D(x, 0.055, 0)
            if open.contains(finger) {
                joints[finger + "PIP"] = Point3D(x, 0.08, 0)
                joints[finger + "DIP"] = Point3D(x, 0.10, 0)
                joints[finger + "Tip"] = Point3D(x, 0.12, 0)
            } else {
                joints[finger + "PIP"] = Point3D(x, 0.07, -0.015)
                joints[finger + "DIP"] = Point3D(x, 0.045, -0.025)
                joints[finger + "Tip"] = Point3D(x, 0.035, -0.015)
            }
        }
        return joints
    }

    /// Image landmarks for a hand whose palm is centered on `center` with wrist-to-knuckle
    /// distance `size`, and whose index fingertip is at `aim` (the palm center by default).
    static func image(center: Point, size: Double, aim: Point) -> [String: Point] {
        [
            "wrist": Point(center.x, center.y + size / 2),
            "middleMCP": Point(center.x, center.y - size / 2),
            "indexMCP": Point(center.x - 0.2 * size, center.y - 0.45 * size),
            "littleMCP": Point(center.x + 0.2 * size, center.y + 0.45 * size),
            "indexTip": aim
        ]
    }

    static func hand(_ pose: Pose, at center: Point, size: Double = 0.15, aim: Point? = nil) -> TrackedHand {
        TrackedHand(image: image(center: center, size: size, aim: aim ?? center),
                    world: world(pose), handedness: .right)
    }
}

/// Collects frames at a fixed frame rate.
struct SyntheticRecording {
    let source: String
    let interval: Double
    private(set) var time: Double
    private(set) var frames: [HandFrame] = []

    init(source: String = "cam", start: Double = 1, fps: Double = 25) {
        self.source = source; time = start; interval = 1 / fps
    }

    /// Adds frames for `seconds`, calling `hands` with the elapsed time within the segment.
    mutating func hold(_ seconds: Double, _ hands: (Double) -> [TrackedHand]) {
        let end = time + seconds
        let begin = time
        while time < end - 1e-9 {
            frames.append(HandFrame(source: source, time: time, aspectRatio: 1, hands: hands(time - begin)))
            time += interval
        }
    }

    var recording: LandmarkRecording { LandmarkRecording(frames: frames) }
}
