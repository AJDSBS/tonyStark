import Foundation
import Intent

/// The sounds the hologram makes. Pitched cues carry a semitone offset from A4 (440 Hz), so the pitch of a zoom or rotate
/// tick follows the value the hand is changing and the set of distinct cues stays small enough to cache.
public enum SoundCue: Hashable, Sendable {
    case confirm
    case radialOpen
    case tick
    case select
    case zoomTick(semitone: Int)
    case rotateTick(semitone: Int)
    /// -1 sweeps toward the left speaker, +1 toward the right, 0 stays put.
    case whoosh(direction: Int)
    case thud
    case sweep
    case spaceSwipe(direction: Int)
    case error

    public static func zoom(factor: Double) -> SoundCue {
        .zoomTick(semitone: max(-12, min(12, Int((12 * log2(max(0.01, factor))).rounded()))))
    }

    /// Twelve degrees of rotation per semitone.
    public static func rotate(radians: Double) -> SoundCue {
        .rotateTick(semitone: max(-12, min(12, Int((radians * 180 / .pi / 12).rounded()))))
    }

    /// The cue without its parameters, the unit the rate limit counts.
    public var kind: String {
        switch self {
        case .confirm: return "confirm"
        case .radialOpen: return "radialOpen"
        case .tick: return "tick"
        case .select: return "select"
        case .zoomTick: return "zoomTick"
        case .rotateTick: return "rotateTick"
        case .whoosh: return "whoosh"
        case .thud: return "thud"
        case .sweep: return "sweep"
        case .spaceSwipe: return "spaceSwipe"
        case .error: return "error"
        }
    }

    /// Higher wins when sounds compete: ticks 1, confirmations and the menu opening 2, gestures that move things 3, results 4, errors 5.
    public var priority: Int {
        switch self {
        case .tick, .zoomTick, .rotateTick: return 1
        case .confirm, .radialOpen: return 2
        case .whoosh, .thud, .sweep, .spaceSwipe: return 3
        case .select: return 4
        case .error: return 5
        }
    }

    /// Seconds before the same kind of cue may start again.
    public var minimumInterval: Double {
        switch self {
        case .tick, .zoomTick, .rotateTick: return 0.06
        default: return 0.12
        }
    }

    public var duration: Double {
        switch self {
        case .confirm: return 0.17
        case .radialOpen: return 0.3
        case .tick: return 0.03
        case .select: return 0.3
        case .zoomTick, .rotateTick: return 0.05
        case .whoosh: return 0.28
        case .thud: return 0.32
        case .sweep: return 0.42
        case .spaceSwipe: return 0.22
        case .error: return 0.26
        }
    }

    /// The loudest sample a cue is scaled to, before panning.
    public var targetPeak: Float {
        switch self {
        case .tick, .zoomTick, .rotateTick: return 0.35
        case .confirm, .radialOpen, .spaceSwipe: return 0.42
        case .whoosh, .sweep: return 0.5
        case .select, .thud: return 0.55
        case .error: return 0.5
        }
    }

    static func frequency(semitone: Int) -> Double { 440 * pow(2, Double(semitone) / 12) }
}

/// A cue and where on the screen it came from, -1 (left edge) to 1 (right edge).
public struct SoundRequest: Equatable, Sendable {
    public var cue: SoundCue
    public var pan: Double
    public init(_ cue: SoundCue, pan: Double = 0) { self.cue = cue; self.pan = pan }
}

/// Chooses a cue for each hologram event and pans it to the event's position on the desktop.
public struct SoundDesign {
    public var desktop = CGRect(x: 0, y: 0, width: 1470, height: 956)
    /// Where each display sits, so a flick sweeps toward the screen it is sent to.
    public var displays: [DisplayID: CGRect] = [:]
    public static let zoomStep = 0.04
    public static let rotationStep = 6.0 * .pi / 180

    private var lastX: Double?
    private var lastHighlight: Int?
    private var tickedZoom = 1.0
    private var tickedRotation = 0.0

    public init() {}

    private func pan(_ x: Double?) -> Double {
        guard let x = x ?? lastX, desktop.width > 0 else { return 0 }
        return max(-0.9, min(0.9, (x - Double(desktop.midX)) / (Double(desktop.width) / 2)))
    }

    public mutating func requests(for event: HologramEvent) -> [SoundRequest] {
        switch event {
        case .recognized:
            return [SoundRequest(.confirm, pan: pan(nil))]
        case .radialOpened(let center, _):
            lastX = Double(center.x); lastHighlight = nil
            return [SoundRequest(.radialOpen, pan: pan(lastX))]
        case .radialHighlighted(let index):
            defer { lastHighlight = index }
            guard let index, index != lastHighlight else { return [] }
            return [SoundRequest(.tick, pan: pan(nil))]
        case .radialConfirmed:
            return [SoundRequest(.select, pan: pan(nil))]
        case .radialClosed, .windowDropped:
            return []
        case .windowLifted(let preview):
            lastX = Double(preview.frame.midX)
            return []
        case .windowMoved(let point):
            lastX = Double(point.x)
            return []
        case .windowSent(let id):
            let direction = displays[id].flatMap { target in lastX.map { Double(target.midX) > $0 ? 1 : -1 } } ?? 0
            return [SoundRequest(.whoosh(direction: direction), pan: pan(nil))]
        case .windowTossed:
            return [SoundRequest(.thud, pan: pan(nil))]
        case .transform(let zoom, let rotation, let center):
            lastX = Double(center.x)
            var out: [SoundRequest] = []
            if abs(log(zoom / tickedZoom)) >= log(1 + Self.zoomStep) { tickedZoom = zoom; out.append(SoundRequest(.zoom(factor: zoom), pan: pan(lastX))) }
            if abs(rotation - tickedRotation) >= Self.rotationStep { tickedRotation = rotation; out.append(SoundRequest(.rotate(radians: rotation), pan: pan(lastX))) }
            return out
        case .transformEnded:
            tickedZoom = 1; tickedRotation = 0
            return []
        case .dismissed:
            return [SoundRequest(.sweep, pan: pan(nil))]
        case .spaceSwiped(let direction):
            return [SoundRequest(.spaceSwipe(direction: direction == .right ? 1 : -1), pan: 0)]
        case .confirmationAsked:
            return [SoundRequest(.tick, pan: 0)]
        case .confirmationEnded(let confirmed):
            return confirmed == nil ? [] : [SoundRequest(confirmed == true ? .select : .sweep, pan: 0)]
        case .helpShown:
            return [SoundRequest(.radialOpen, pan: 0)]
        case .helpHidden, .voiceStatus:
            return []
        }
    }
}
