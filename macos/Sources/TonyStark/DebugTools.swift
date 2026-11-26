import AppKit
import Diagnostics
import HUD
import Intent
import Perception
import UniformTypeIdentifiers

/// The Debug menu: the timing overlay and log, landmark recording, and headless replay.
final class DebugTools: NSObject, NSMenuItemValidation {
    static let recordingType = UTType(filenameExtension: "tslm") ?? .data

    let latency = LatencyMonitor()
    private let overlay = TimingOverlay()
    private let log = TimingLog()
    private var logging = false
    private(set) var recorder: LandmarkRecorder?
    private var lastOverlayUpdate = 0.0
    /// What a replay needs to know about the current screens and calibration.
    var session: () -> ReplaySession? = { nil }
    var report: (String) -> Void = { _ in }

    static var recordingsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TonyStark/Recordings", isDirectory: true)
    }

    /// A fresh menu each call; AppKit allows a menu item in one menu only.
    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Debug")
        menu.autoenablesItems = true
        for (title, action) in [("Show timing overlay", #selector(toggleOverlay)),
                                ("Log timing to file", #selector(toggleLogging)),
                                ("Start landmark recording", #selector(toggleRecording)),
                                ("Replay recording…", #selector(replayRecording)),
                                ("Show recordings in Finder", #selector(revealRecordings))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleOverlay): item.state = overlay.isVisible ? .on : .off
        case #selector(toggleLogging): item.state = logging ? .on : .off
        case #selector(toggleRecording):
            item.title = recorder == nil ? "Start landmark recording" : "Stop landmark recording"
            item.state = recorder == nil ? .off : .on
        default: break
        }
        return true
    }

    /// Call from the app's timer: refreshes the overlay and writes the periodic log line.
    func tick(at now: Double) {
        guard overlay.isVisible || logging else { return }
        let snapshot = latency.snapshot()
        if overlay.isVisible, now - lastOverlayUpdate >= 0.25 {
            lastOverlayUpdate = now
            overlay.update(snapshot)
        }
        if logging { log.report(snapshot, at: now) }
    }

    @objc private func toggleOverlay() {
        if overlay.isVisible { overlay.hide() } else { overlay.show(); overlay.update(latency.snapshot()) }
    }

    @objc private func toggleLogging() {
        logging.toggle()
        log.setFile(logging ? TimingLog.defaultFileURL : nil)
        report(logging ? "Logging frame timing to the unified log (category timing) and \(TimingLog.defaultFileURL.path)."
                       : "Stopped logging frame timing.")
    }

    @objc private func toggleRecording() {
        if let recorder {
            recorder.close()
            self.recorder = nil
            report("Saved \(recorder.frameCount) frames to \(recorder.url.path). Replay it from Debug → Replay recording….")
            return
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = Self.recordingsFolder.appendingPathComponent("landmarks-\(stamp).tslm")
        do {
            recorder = try LandmarkRecorder(url: url, context: (try? session()?.encoded()) ?? Data())
            report("Recording hand landmarks while cameras run. No camera images are saved.")
        } catch {
            report("Could not start recording: \(error.localizedDescription)")
        }
    }

    @objc private func replayRecording() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.recordingType]
        panel.directoryURL = Self.recordingsFolder
        panel.message = "Choose a landmark recording to replay through Gestures and Intent."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let result = try Replay.run(LandmarkRecording(contentsOf: url))
            var lines = ["\(result.frames) frames over \(String(format: "%.2f", result.duration)) s", "\(result.actions.count) actions", ""]
            lines += result.actions.map { String(format: "%8.3f  ", $0.time) + "\($0.command)" }
            let reportURL = url.deletingPathExtension().appendingPathExtension("replay.txt")
            try lines.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
            let alert = NSAlert()
            alert.messageText = "Replayed \(url.lastPathComponent)"
            alert.informativeText = "\(result.frames) frames, \(result.actions.count) actions. The full command list is in \(reportURL.lastPathComponent)."
            alert.addButton(withTitle: "Show report")
            alert.addButton(withTitle: "Done")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([reportURL]) }
        } catch {
            report("Replay failed: \(error)")
        }
    }

    @objc private func revealRecordings() {
        try? FileManager.default.createDirectory(at: Self.recordingsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.recordingsFolder)
    }

    func stopRecording() {
        recorder?.close()
        recorder = nil
    }
}
