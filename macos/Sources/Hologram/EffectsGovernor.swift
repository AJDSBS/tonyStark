import Foundation

/// How much decoration the renderer draws. Each level drops one kind of effect, so a slow frame costs glow before it costs frames.
public enum EffectsLevel: Int, Comparable, Sendable {
    case full = 0
    case noTrails
    case noGlow
    case minimal

    public static func < (a: EffectsLevel, b: EffectsLevel) -> Bool { a.rawValue < b.rawValue }
}

/// Watches the renderer's frame time and steps the effects down when frames run over budget and back up, one step at a time,
/// after a long stretch of headroom. It never skips a frame itself: the renderer keeps drawing every refresh.
public struct EffectsGovernor {
    public private(set) var level = EffectsLevel.full
    public private(set) var averageMilliseconds = 0.0
    public var budgetMilliseconds: Double
    public var smoothing = 0.2
    public var framesToDrop = 6
    public var framesToRecover = 180
    private var over = 0
    private var under = 0

    /// `budgetMilliseconds` is the share of a 60 fps frame the hologram may use.
    public init(budgetMilliseconds: Double = 8) { self.budgetMilliseconds = budgetMilliseconds }

    @discardableResult
    public mutating func record(frameMilliseconds: Double) -> EffectsLevel {
        averageMilliseconds = averageMilliseconds == 0 ? frameMilliseconds : averageMilliseconds + smoothing * (frameMilliseconds - averageMilliseconds)
        if averageMilliseconds > budgetMilliseconds {
            over += 1; under = 0
            if over >= framesToDrop, let next = EffectsLevel(rawValue: level.rawValue + 1) { level = next; over = 0 }
        } else if averageMilliseconds < budgetMilliseconds * 0.6 {
            under += 1; over = 0
            if under >= framesToRecover, let previous = EffectsLevel(rawValue: level.rawValue - 1) { level = previous; under = 0 }
        } else {
            over = 0; under = 0
        }
        return level
    }
}
