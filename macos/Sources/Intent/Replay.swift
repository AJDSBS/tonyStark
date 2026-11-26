import Diagnostics
import Foundation
import Gestures
import Perception

public struct TimedCommand: Equatable {
    public let time: Double
    public let command: Command
}

public struct TimedHologramEvent: Equatable {
    public let time: Double
    public let event: HologramEvent
}

public struct ReplayResult {
    public var frames = 0
    public var duration = 0.0
    /// Every command the engine issued, including housekeeping.
    public var commands: [TimedCommand] = []
    /// Distinct consecutive gesture status lines, as the HUD would have shown them.
    public var gestureLabels: [String] = []
    /// Every hologram event the engine emitted, with the time it did.
    public var hologramEvents: [TimedHologramEvent] = []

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
    var now = 0.0
    var hologramEvents: [TimedHologramEvent] = []
    func hologram(_ event: HologramEvent) { hologramEvents.append(TimedHologramEvent(time: now, event: event)) }
}

/// The Gestures and Intent pipeline with a silent presenter and a recording executor,
/// stepped by the caller. Replay and the simulation bench drive it; `wall` is the
/// time the app would have seen the frame or timer tick, which can be later than the
/// frame's capture time.
public final class ReplayEngine {
    public let session: ReplaySession
    public let engine: IntentEngine
    private let context: ReplayContext
    private let presenter = ReplayPresenter()
    private let recorder = CommandRecorder()

    public init(session: ReplaySession, smoothing: CursorSmoothing = .smooth(.standard), interaction: InteractionProfile = .legacy) {
        self.session = session
        context = ReplayContext(session)
        engine = IntentEngine(context: context, executor: recorder, presenter: presenter, layout: session.layout)
        engine.smoothing = smoothing
        engine.profile = interaction
    }

    public var commands: [TimedCommand] { recorder.commands }
    public var gestureLabels: [String] { presenter.gestureLabels }
    /// Every hologram event the engine emitted, with the wall time it did.
    public var hologramEvents: [TimedHologramEvent] { presenter.hologramEvents }

    public func process(_ frame: HandFrame, wall: Double) {
        recorder.now = wall; presenter.now = wall
        engine.process(frame)
    }

    public func expire(wall: Double) {
        recorder.now = wall; presenter.now = wall
        engine.expire(at: wall)
    }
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
        let replay = ReplayEngine(session: session)
        var result = ReplayResult()
        guard let first = recording.frames.first, let last = recording.frames.last else { return result }
        var nextTick = first.time + tick
        func advance(to time: Double) {
            while nextTick < time {
                replay.expire(wall: nextTick)
                nextTick += tick
            }
        }
        for frame in recording.frames {
            advance(to: frame.time)
            replay.process(frame, wall: frame.time)
        }
        advance(to: last.time + tail)
        result.frames = recording.frames.count
        result.duration = last.time - first.time
        result.commands = replay.commands
        result.gestureLabels = replay.gestureLabels
        result.hologramEvents = replay.hologramEvents
        return result
    }
}
