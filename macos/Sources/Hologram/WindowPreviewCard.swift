import Foundation
import Intent

/// Supplies the thumbnail for a mid-air preview (macOS: ScreenCaptureKit). The scene refers to it by window id, so the
/// renderer asks for the image once and keeps it as a texture.
public protocol WindowSnapshotProvider: AnyObject {
    /// A PNG or JPEG of the window, or nil when it cannot be captured (no permission, window gone).
    func snapshot(of preview: WindowPreview) -> Data?
}

/// The window held in mid-air: a card that follows the hand on a spring, tilts with its velocity, leaves a ghost where
/// the window was, and animates the flick, toss and drop. Positions are global desktop points.
public struct WindowPreviewCard: Equatable {
    public enum Phase: Equatable {
        case held
        case sent(to: CGPoint)
        case tossed
        case dropped
    }

    public struct Spring: Equatable {
        public var stiffness = 260.0
        public var damping = 26.0
    }

    public let preview: WindowPreview
    public private(set) var position: CGPoint
    public private(set) var velocity = CGPoint.zero
    public private(set) var target: CGPoint
    public private(set) var phase = Phase.held
    public private(set) var trail: [CGPoint] = []
    public private(set) var scale = 1.0
    public private(set) var fade = 1.0
    public private(set) var ghostFade = 1.0
    public private(set) var spin = 0.0
    public var spring = Spring()
    public var followsInstantly = false

    private var phaseStart: Double
    private var lastTime: Double
    private let liftStart: Double

    public static let maximumTilt = 0.38
    public static let trailLength = 14
    public static let sendDuration = 0.5
    public static let tossDuration = 0.5
    public static let dropDuration = 0.4

    public init(preview: WindowPreview, at point: CGPoint, time: Double) {
        self.preview = preview; position = point; target = point; phaseStart = time; lastTime = time; liftStart = time
    }

    public mutating func follow(_ point: CGPoint) { if phase == .held { target = point } }

    public mutating func send(to center: CGPoint, at time: Double) { phase = .sent(to: center); begin(time) }

    public mutating func toss(velocity release: CGPoint, at time: Double) {
        phase = .tossed; velocity = release; begin(time)
        spin = max(-1.2, min(1.2, Double(release.x) / 4000))
    }

    public mutating func drop(at time: Double) { phase = .dropped; begin(time) }

    private mutating func begin(_ time: Double) { phaseStart = time }

    /// True when nothing of the card is left to draw.
    public var isFinished: Bool { phase != .held && fade <= 0.001 && ghostFade <= 0.001 }

    /// Eased growth from the lifted window's size, 0 at the grab and 1 once the card is up.
    public func lift(at time: Double) -> Double {
        let t = max(0, min(1, (time - liftStart) / 0.18))
        return 1 - pow(1 - t, 3)
    }

    /// Advances the physics to `time` in fixed sub-steps so a slow frame cannot make the spring unstable.
    public mutating func advance(to time: Double) {
        guard time > lastTime else { return }
        var cursor = lastTime
        let end = min(time, lastTime + 1)
        lastTime = time
        let step = 1.0 / 240
        while cursor < end - 1e-9 {
            let h = min(step, end - cursor)
            cursor += h
            integrate(h, now: cursor)
        }
    }

    private mutating func integrate(_ h: Double, now: Double) {
        let elapsed = max(0, now - phaseStart)
        switch phase {
        case .held:
            if followsInstantly { position = target; velocity = .zero } else { springToward(target, h) }
        case .sent(let center):
            springToward(center, h, stiffnessScale: 2.4)
            scale = 1 - 0.5 * min(1, elapsed / Self.sendDuration)
            fade = max(0, 1 - max(0, elapsed - 0.15) / (Self.sendDuration - 0.15))
            ghostFade = max(0, 1 - elapsed / 0.3)
        case .tossed:
            let drag = exp(-1.6 * h)
            velocity = CGPoint(x: velocity.x * drag, y: velocity.y * drag)
            position = CGPoint(x: position.x + velocity.x * h, y: position.y + velocity.y * h)
            scale = 1 - 0.35 * min(1, elapsed / Self.tossDuration)
            fade = max(0, 1 - elapsed / Self.tossDuration)
            ghostFade = max(0, 1 - elapsed / 0.25)
        case .dropped:
            if followsInstantly { position = target; velocity = .zero } else { springToward(target, h) }
            scale = 1 + 0.05 * exp(-elapsed * 12) * cos(elapsed * 30)
            fade = max(0, 1 - max(0, elapsed - 0.1) / (Self.dropDuration - 0.1))
            ghostFade = max(0, 1 - elapsed / 0.25)
        }
        if trail.last.map({ hypot(Double($0.x - position.x), Double($0.y - position.y)) > 6 }) ?? true {
            trail.append(position)
            if trail.count > Self.trailLength { trail.removeFirst() }
        }
    }

    private mutating func springToward(_ goal: CGPoint, _ h: Double, stiffnessScale: Double = 1) {
        let k = spring.stiffness * stiffnessScale, c = spring.damping * sqrt(stiffnessScale)
        let ax = k * Double(goal.x - position.x) - c * Double(velocity.x)
        let ay = k * Double(goal.y - position.y) - c * Double(velocity.y)
        velocity = CGPoint(x: Double(velocity.x) + ax * h, y: Double(velocity.y) + ay * h)
        position = CGPoint(x: Double(position.x) + Double(velocity.x) * h, y: Double(position.y) + Double(velocity.y) * h)
    }

    /// Tilt about the horizontal and vertical axes and spin about the normal, leaning into the motion.
    public var tilt: (x: Double, y: Double, rotation: Double) {
        if followsInstantly { return (0, 0, 0) }
        func lean(_ v: CGPoint) -> (Double, Double) {
            (max(-1, min(1, Double(v.y) / 2400)) * Self.maximumTilt, max(-1, min(1, Double(v.x) / 2400)) * Self.maximumTilt)
        }
        let (x, y) = lean(velocity)
        return (x, y, spin + max(-1, min(1, Double(velocity.x) / 6000)) * 0.12)
    }
}
