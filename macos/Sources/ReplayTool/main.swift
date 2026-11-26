import Foundation
import Intent
import Perception

// Usage: tonystark-replay <recording.tslm>
// Feeds a recording through Gestures and Intent with no camera or screen and prints
// the commands they issue.

let arguments = Array(CommandLine.arguments.dropFirst())
guard let path = arguments.first(where: { !$0.hasPrefix("--") }) else {
    FileHandle.standardError.write(Data("usage: tonystark-replay <recording.tslm>\n".utf8))
    exit(2)
}
do {
    let recording = try LandmarkRecording(contentsOf: URL(fileURLWithPath: path))
    let result = try Replay.run(recording)
    print("\(result.frames) frames over \(String(format: "%.2f", result.duration)) s · \(result.actions.count) actions")
    for entry in result.actions {
        print(String(format: "%8.3f  ", entry.time) + "\(entry.command)")
    }
} catch {
    FileHandle.standardError.write(Data("replay failed: \(error)\n".utf8))
    exit(1)
}
