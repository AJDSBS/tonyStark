import Foundation
import Perception

public protocol Interpolatable {
    static func mix(_ a: Self, _ b: Self, _ u: Double) -> Self
}

extension Double: Interpolatable {
    public static func mix(_ a: Double, _ b: Double, _ u: Double) -> Double { a + (b - a) * u }
}

extension Point: Interpolatable {
    public static func mix(_ a: Point, _ b: Point, _ u: Double) -> Point {
        Point(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u)
    }
}

extension HandPoseBlend: Interpolatable {
    public static func mix(_ a: HandPoseBlend, _ b: HandPoseBlend, _ u: Double) -> HandPoseBlend { a.mixed(with: b, u) }
}

public enum Ease {
    case linear, smooth, minimumJerk

    func apply(_ u: Double) -> Double {
        let t = min(1, max(0, u))
        switch self {
        case .linear: return t
        case .smooth: return t * t * (3 - 2 * t)
        case .minimumJerk: return t * t * t * (10 - 15 * t + 6 * t * t)
        }
    }
}

/// A value that changes over time in eased steps.
public struct Track<Value: Interpolatable> {
    private struct Segment {
        let start: Double, end: Double
        let from: Value, to: Value
        let ease: Ease
    }
    private var segments: [Segment] = []
    private let initial: Value

    public init(_ initial: Value) { self.initial = initial }

    public var last: Value { segments.last?.to ?? initial }

    public mutating func append(from start: Double, to end: Double, value: Value, ease: Ease) {
        segments.append(Segment(start: start, end: end, from: last, to: value, ease: ease))
    }

    public func value(at time: Double) -> Value {
        guard let first = segments.first, time > first.start else { return initial }
        // Segments are appended in time order, so a binary search finds the one that covers `time`.
        var low = 0, high = segments.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if segments[mid].start <= time { low = mid } else { high = mid - 1 }
        }
        let s = segments[low]
        if time >= s.end { return s.to }
        return Value.mix(s.from, s.to, s.ease.apply((time - s.start) / max(1e-9, s.end - s.start)))
    }
}

/// What one hand physically does: its pose and the image position of the middle of its
/// palm over time, and when it is out of view. This is the ground truth that sensor noise is
/// then added to.
public struct HandTimeline {
    public private(set) var pose: Track<HandPoseBlend>
    public private(set) var center: Track<Point>
    /// How far the palm is from the camera, as a multiple of the sensor profile's distance. Pushing a palm at the camera
    /// takes it below 1 and the hand looks larger.
    public private(set) var depth = Track<Double>(1)
    public private(set) var absences: [Range<Double>] = []
    public private(set) var time: Double
    public var shape: HandShape?

    public init(start: Double = 0, pose: HandPoseBlend, center: Point, shape: HandShape? = nil) {
        self.pose = Track(pose); self.center = Track(center); time = start; self.shape = shape
    }

    public var currentPose: HandPoseBlend { pose.last }
    public var currentCenter: Point { center.last }
    public var currentDepth: Double { depth.last }

    public func isPresent(at t: Double) -> Bool { !absences.contains { $0.contains(t) } }

    /// Keeps the hand as it is.
    public mutating func hold(_ duration: Double) { time += duration * Self.holdStretch }

    /// How much longer every hold lasts: a person who needs twice as long to settle into a pose holds each one twice as
    /// long. Scenarios are written for an ordinary hand, so the bench sets this while it builds one for someone slower.
    nonisolated(unsafe) public static var holdStretch = 1.0

    /// Changes pose and/or moves the palm over `duration` seconds.
    public mutating func go(pose newPose: HandPoseBlend? = nil, to newCenter: Point? = nil, depth newDepth: Double? = nil, over duration: Double,
                            ease: Ease = .smooth, moveEase: Ease = .minimumJerk) {
        let end = time + duration
        if let newPose { pose.append(from: time, to: end, value: newPose, ease: ease) }
        if let newCenter { center.append(from: time, to: end, value: newCenter, ease: moveEase) }
        if let newDepth { depth.append(from: time, to: end, value: newDepth, ease: moveEase) }
        time = end
    }

    /// Snaps to a pose over a typical 0.12 s hand transition, then holds it.
    public mutating func pose(_ newPose: HandPoseBlend, hold duration: Double, transition: Double = 0.12) {
        go(pose: newPose, over: transition)
        hold(max(0, duration - transition))
    }

    /// Follows `path` (palm position by seconds since now) for `duration`, sampled at 120 Hz.
    public mutating func follow(_ duration: Double, _ path: (Double) -> Point) {
        let step = 1.0 / 120
        var elapsed = 0.0
        while elapsed < duration - 1e-9 {
            let next = min(duration, elapsed + step)
            center.append(from: time + elapsed, to: time + next, value: path(next), ease: .linear)
            elapsed = next
        }
        time += duration
    }

    /// Follows `shape` (pose by seconds since now) for `duration`, sampled at 60 Hz.
    public mutating func followPose(_ duration: Double, _ shape: (Double) -> HandPoseBlend) {
        let step = 1.0 / 60
        var elapsed = 0.0
        while elapsed < duration - 1e-9 {
            let next = min(duration, elapsed + step)
            pose.append(from: time + elapsed, to: time + next, value: shape(next), ease: .linear)
            elapsed = next
        }
        time += duration
    }

    /// Moves the clock back so a second track can be laid over the same stretch, such as a palm path
    /// over a finger motion. Track segments must still be appended in time order within each track.
    public mutating func rewind(_ duration: Double) { time -= duration }

    /// The hand leaves the camera view.
    public mutating func absent(_ duration: Double) {
        absences.append(time..<(time + duration))
        time += duration
    }
}
