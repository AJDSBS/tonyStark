import Foundation
import Perception

/// How a grabbed window was let go: a fast stroke up tosses it away, a fast stroke to the side flicks it to the next
/// screen, anything else drops it where it is.
public struct ReleaseStroke: Equatable {
    public enum Direction: Equatable { case left, right, up }
    public var direction: Direction
    /// Screen points per second.
    public var velocity: Point
    /// Where the window was when the stroke began.
    public var start: Point
}

/// The path a grabbed window took, in screen points, kept just long enough to say how it was released.
public struct ReleaseTrack {
    private var samples: [(time: Double, point: Point)] = []
    private let timeScale: Double
    /// Speed in display widths per second (heights for a stroke upward), so one threshold serves a laptop and a projector.
    private static let minimumSpeed = 1.4
    private static let minimumLength = 0.1
    private static let window = 0.2

    public init(timeScale: Double = 1) { self.timeScale = timeScale }

    public mutating func reset() { samples.removeAll(keepingCapacity: true) }

    public mutating func add(_ point: Point, at time: Double) {
        samples.append((time, point))
        while let first = samples.first, time - first.time > 0.5 { samples.removeFirst() }
    }

    /// The release stroke, or nil for an ordinary drop: the fastest tenth of a second or so within the last fifth of a second
    /// of the drag, so a stroke that ends a moment before the fingers open still counts, and a hand that sped up and then
    /// stopped for a while does not. A stroke steeper than 30° from level or from straight up is ambiguous and counts as a
    /// drop, so toss and flick never compete.
    public func stroke(displayWidth: Double, displayHeight: Double) -> ReleaseStroke? {
        guard let last = samples.last, let first = samples.first(where: { last.time - $0.time <= Self.window * timeScale }),
              displayWidth > 0, displayHeight > 0 else { return nil }
        let recent = samples.filter { last.time - $0.time <= Self.window * timeScale }
        let slope = tan(30.0 * .pi / 180)
        let netX = last.point.x - first.point.x, netY = last.point.y - first.point.y
        let direction: ReleaseStroke.Direction
        if abs(netY) <= slope * abs(netX) { direction = netX > 0 ? .right : .left }
        else if netY < 0, abs(netX) <= slope * abs(netY) { direction = .up }
        else { return nil }
        var best: (speed: Double, stroke: ReleaseStroke)?
        for (i, from) in recent.enumerated() {
            for to in recent[(i + 1)...] {
                let span = to.time - from.time
                guard span >= 0.07, span <= 0.14 * timeScale else { continue }
                let along = direction == .up ? (from.point.y - to.point.y) / displayHeight : abs(to.point.x - from.point.x) / displayWidth
                let signed = direction == .left ? from.point.x - to.point.x : direction == .right ? to.point.x - from.point.x : along * displayHeight
                guard signed > 0, along >= Self.minimumLength, along / span >= Self.minimumSpeed / timeScale, along / span > (best?.speed ?? 0) else { continue }
                best = (along / span, ReleaseStroke(direction: direction, velocity: Point((to.point.x - from.point.x) / span, (to.point.y - from.point.y) / span),
                                                    start: from.point))
            }
        }
        return best?.stroke
    }
}
