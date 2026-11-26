import Foundation
import Gestures
import Intent
import Perception

/// What the user sees move on screen. The bench samples it at the display's refresh rate.
public protocol CursorRenderer: AnyObject {
    /// Called for every command the engine issues, with the wall time it was issued.
    func observe(_ command: TimedCommand)
    /// Where the cursor is drawn at `wall`, or nil while Tony Stark is not driving it.
    func position(at wall: Double) -> CGPoint?
}

/// The Phase 0 behavior: the pointer jumps to each cursor command when it arrives and stays put until the next.
public final class CommandStreamCursor: CursorRenderer {
    private var last: CGPoint?
    public init() {}
    public func observe(_ command: TimedCommand) {
        switch command.command {
        case .moveCursor(let p), .dragWindow(to: let p): last = p
        case .releaseWindow, .clearSelection: break
        default: break
        }
    }
    public func position(at wall: Double) -> CGPoint? { last }
}

/// The smoothed cursor: the engine's latest aim sample carried forward to the instant the display refreshes.
public final class TrackCursor: CursorRenderer {
    private let engine: IntentEngine
    public init(engine: IntentEngine) { self.engine = engine }
    public func observe(_ command: TimedCommand) {}
    public func position(at wall: Double) -> CGPoint? { engine.cursor(at: wall) }
}

public struct CursorSample {
    public let wall: Double
    public let position: CGPoint?
}

/// One scenario played through one sensor profile and the Gestures and Intent pipeline.
public struct RunResult {
    public let scenario: Scenario
    public let profile: SensorProfile
    public let seed: UInt64
    public let session: ReplaySession
    public let stream: SyntheticStream
    public let commands: [TimedCommand]
    public let cursor: [CursorSample]
    /// What the engine told the holographic HUD, with the time it did.
    public var hologramEvents: [TimedHologramEvent] = []
    /// The distinct status lines the engine showed, in order.
    public var gestureLabels: [String] = []
    /// Wall-clock microseconds the Gestures and Intent pipeline spent on each frame.
    public var frameMicroseconds: [Double] = []

    public var observedKinds: [String] { Self.kinds(commands) }

    /// Command names with runs of cursor moves, scrolls and drags collapsed, and the engine's
    /// housekeeping releases and selection clears left out. A drag also moves the pointer, so
    /// the cursor move that goes with each drag step is not listed separately.
    public static func kinds(_ commands: [TimedCommand]) -> [String] {
        var out: [String] = []
        for entry in commands {
            let name: String
            switch entry.command {
            case .moveCursor: name = "moveCursor"
            case .scroll: name = "scroll"
            case .click(_, let selectWindow): name = selectWindow ? "clickSelectingWindow" : "click"
            case .minimizeSelectedWindow: name = "minimize"
            case .missionControl: name = "missionControl"
            case .grabWindow: name = "grab"
            case .dragWindow: name = "drag"
            case .closeBrowserTab: name = "closeBrowserTab"
            case .zoom: name = "zoom"
            case .rotate: name = "rotate"
            case .moveWindowToDisplay: name = "moveWindowToDisplay"
            case .closeGrabbedWindow: name = "closeGrabbedWindow"
            case .dismiss: name = "dismiss"
            case .switchSpace(let direction): name = "switchSpace.\(direction.rawValue)"
            case .plugin(let id, _): name = "plugin.\(id)"
            case .spoken: name = "spoken"
            case .releaseWindow, .clearSelection: continue
            }
            if out.last == name, ["moveCursor", "scroll", "drag", "zoom", "rotate"].contains(name) { continue }
            if name == "moveCursor", out.last == "grab" || out.last == "drag" { continue }
            out.append(name)
        }
        return out
    }

    /// Where the user's finger is on the display at a scenario time, with no sensor error.
    public func truthScreen(at scenarioTime: Double) -> CGPoint? {
        guard let tip = stream.truthAim(scenarioTime), let route = session.routes.first,
              let mapped = route.mapping.map(tip), let bounds = session.layout.bounds(of: route.displayID) else { return nil }
        let x = min(1, max(0, mapped.x)), y = min(1, max(0, mapped.y))
        return session.layout.clamp(CGPoint(x: bounds.minX + x * (bounds.width - 1), y: bounds.minY + y * (bounds.height - 1)))
    }
}

public enum BenchRunner {
    /// 2560 × 1440 points, the display the scorecard's pixel figures refer to.
    public static let display = CGSize(width: 2560, height: 1440)

    public static func session() -> ReplaySession { .standard(cameraID: "sim", display: display) }

    public static func seed(scenario: String, profile: String, index: Int) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(scenario)|\(profile)|\(index)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return hash
    }

    /// `makeRenderer` replaces the cursor the smoothing mode implies, for tests that supply a known cursor.
    public static func run(_ spec: ScenarioSpec, profile: SensorProfile, seed: UInt64, smoothing: CursorSmoothing = .legacy,
                           replaySession: ReplaySession? = nil, interaction: InteractionProfile = .legacy,
                           makeRenderer: ((ReplayEngine) -> CursorRenderer)? = nil) -> RunResult {
        var random = SeededRandom(seed: seed).forked("scenario")
        return run(spec.make(profile, &random), profile: profile, seed: seed, smoothing: smoothing, replaySession: replaySession,
                   interaction: interaction, makeRenderer: makeRenderer)
    }

    /// `replaySession` is the display and calibration the run uses (the 2560 × 1440 bench display by default) and
    /// `interaction` the person's profile.
    public static func run(_ scenario: Scenario, profile: SensorProfile, seed: UInt64, smoothing: CursorSmoothing = .legacy,
                           replaySession: ReplaySession? = nil, interaction: InteractionProfile = .legacy,
                           makeRenderer: ((ReplayEngine) -> CursorRenderer)? = nil) -> RunResult {
        let stream = StreamGenerator.generate(scenario, profile: profile, seed: seed)
        let session = replaySession ?? Self.session()
        let replay = ReplayEngine(session: session, smoothing: smoothing, interaction: interaction)
        let renderer: CursorRenderer
        if let makeRenderer { renderer = makeRenderer(replay) }
        else if case .smooth = smoothing { renderer = TrackCursor(engine: replay.engine) }
        else { renderer = CommandStreamCursor() }
        var cursor: [CursorSample] = []
        var micros: [Double] = []
        var seen = 0
        func drain() {
            let commands = replay.commands
            while seen < commands.count { renderer.observe(commands[seen]); seen += 1 }
        }

        let epoch = stream.epoch
        let end = epoch + scenario.duration + Replay.tail
        let displayStep = 1 / profile.displayHz
        var index = 0
        var nextExpire = epoch + Replay.tick, nextDisplay = epoch
        while true {
            let frameWall = index < stream.frames.count ? stream.frames[index].wall : Double.infinity
            let wall = min(frameWall, nextExpire, nextDisplay)
            guard wall <= end else { break }
            if frameWall == wall {
                let started = DispatchTime.now().uptimeNanoseconds
                replay.process(stream.frames[index].frame, wall: wall)
                micros.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1000)
                index += 1
                drain()
            } else if nextExpire == wall {
                replay.expire(wall: wall)
                nextExpire += Replay.tick
                drain()
            } else {
                cursor.append(CursorSample(wall: wall, position: renderer.position(at: wall)))
                nextDisplay += displayStep
            }
        }
        var result = RunResult(scenario: scenario, profile: profile, seed: seed, session: session, stream: stream,
                               commands: replay.commands, cursor: cursor)
        result.frameMicroseconds = micros
        result.hologramEvents = replay.hologramEvents
        result.gestureLabels = replay.gestureLabels
        return result
    }
}
