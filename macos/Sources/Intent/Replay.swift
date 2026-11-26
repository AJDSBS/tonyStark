import Diagnostics
import Foundation
import Gestures
import Perception

public struct TimedCommand: Equatable {
    public let time: Double
    public let command: Command
}

public struct ReplayResult {
    public var frames = 0
    public var duration = 0.0
    /// Every command the engine issued, including housekeeping.
    public var commands: [TimedCommand] = []
    /// Distinct consecutive gesture status lines, as the HUD would have shown them.
    public var gestureLabels: [String] = []

    /// The commands that act on the computer, without the releases and selection clears
    /// the engine sends whenever it resets.
    public var actions: [TimedCommand] {
        commands.filter { $0.command != .releaseWindow && $0.command != .clearSelection }
    }
}

/// Collects commands instead of performing them.
public final class CommandRecorder: CommandExecutor {
    public private(set) var commands: [TimedCommand] = []
    public var now = 0.0
    public var browser = BrowserCloseCandidate(name: "Replay Browser", closesWindow: false)
    public var browserCloseReport: ((String) -> Void)?

    public init() {}

    public func perform(_ command: Command) -> CommandOutcome {
        commands.append(TimedCommand(time: now, command: command))
        return .done
    }
    public func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate? { browser }
    public func forgetPreparedBrowserClose() {}
    public func cancelBrowserClose() {}
}

final class ReplayContext: IntentContext {
    let session: ReplaySession
    init(_ session: ReplaySession) { self.session = session }
    var isLive: Bool { session.live }
    var isCalibrating: Bool { false }
    var selectedCameraID: String? { session.selectedCameraID }
    var pinchSensitivity: Double { session.pinchSensitivity }
    var routes: [Route] { session.routes }
}

final class ReplayPresenter: IntentPresenter {
    var gestureLabels: [String] = []
    func setGesture(_ text: String) { if gestureLabels.last != text { gestureLabels.append(text) } }
    func setStatus(_ text: String) {}
    func setCloseTabStatus(_ text: String) {}
    func hideCloseTabStatus() {}
    func showTarget(at point: CGPoint, message: String, live: Bool) {}
    func hideTarget() {}
}

/// Feeds a recording through the same Gestures and Intent code the app runs, with no
/// camera, window, or screen involved.
public enum Replay {
    /// Interval of the app's expiry timer, which the replay clock reproduces between frames.
    public static let tick = 0.1
    /// Time after the last frame during which the timer keeps running, so a hand that
    /// disappears at the end of a recording still disarms.
    public static let tail = 0.6

    public static func run(_ recording: LandmarkRecording, session: ReplaySession? = nil) throws -> ReplayResult {
        var resolved = session
        if resolved == nil, !recording.context.isEmpty {
            resolved = try ReplaySession(decoding: recording.context)
        }
        let session = resolved ?? .standard(cameraID: recording.frames.first?.source ?? "camera")
        let context = ReplayContext(session)
        let presenter = ReplayPresenter()
        let recorder = CommandRecorder()
        let engine = IntentEngine(context: context, executor: recorder, presenter: presenter, layout: session.layout)
        var result = ReplayResult()
        guard let first = recording.frames.first, let last = recording.frames.last else { return result }
        var nextTick = first.time + tick
        func advance(to time: Double) {
            while nextTick < time {
                recorder.now = nextTick
                engine.expire(at: nextTick)
                nextTick += tick
            }
        }
        for frame in recording.frames {
            advance(to: frame.time)
            recorder.now = frame.time
            engine.process(frame)
        }
        advance(to: last.time + tail)
        result.frames = recording.frames.count
        result.duration = last.time - first.time
        result.commands = recorder.commands
        result.gestureLabels = presenter.gestureLabels
        return result
    }
}
