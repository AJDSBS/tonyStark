import Foundation
import Gestures
import Perception

/// A readable account of one run: the pose the classifier saw in every frame and every command with its time.
public enum BenchTrace {
    public static func describe(_ run: RunResult) -> String {
        var lines = ["\(run.scenario.name) · \(run.profile.name) · \(run.stream.frames.count) frames, expected \(run.scenario.expected)"]
        var merged: [(Double, String)] = []
        var previous = ""
        for delivered in run.stream.frames {
            let frame = delivered.frame
            let poses = frame.hands.map { hand in
                SpatialHandGeometry(image: hand.image, world: hand.world).sample()?.pose.rawValue ?? "none"
            }.joined(separator: "+")
            let label = poses.isEmpty ? "no hand" : poses
            if label != previous { merged.append((frame.time - run.stream.epoch, "pose \(label)")); previous = label }
        }
        for entry in run.commands {
            if case .moveCursor = entry.command, let last = merged.last, last.1.hasPrefix("move") { continue }
            let text = "\(entry.command)"
            merged.append((entry.time - run.stream.epoch, text.hasPrefix("moveCursor") ? "move…" : text))
        }
        for (time, text) in merged.sorted(by: { $0.0 < $1.0 }) { lines.append(String(format: "%7.3f  ", time) + text) }
        return lines.joined(separator: "\n")
    }
}
