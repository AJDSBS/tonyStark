import Foundation
import Intent

/// Which native input put the pointer here. While the hand is aiming it wins: "this" means the target
/// the gesture engine is driving. Once the hand has stopped and the mouse is independently elsewhere,
/// newer mouse samples mean the owner has taken the mouse back.
public enum PointingSource: String, Equatable, Sendable {
    case mouse
    case hand
}

/// Where the user is pointing: the cursor target the gesture engine drives (or the mouse),
/// with when it was there. Voice uses it to resolve "this", "that", "here" and "there".
public struct PointingSample: Equatable, Sendable {
    public var point: CGPoint
    public var timestamp: Double
    public var source: PointingSource

    public init(point: CGPoint, timestamp: Double, source: PointingSource = .mouse) {
        self.point = point; self.timestamp = timestamp; self.source = source
    }
}

public protocol PointingContext: AnyObject {
    /// Pointer positions recorded between two times, oldest first.
    func samples(from: Double, to: Double) -> [PointingSample]
}

/// Keeps recent pointer positions; the app records one per display refresh. Mouse and hand samples share
/// one timeline, but a window with any hand samples returns those alone, so voice points at the same target
/// as the hand instead of averaging in wherever the mouse happened to be.
public final class PointingHistory: PointingContext {
    private var buffer: [PointingSample] = []
    public let capacity: Double

    public init(capacity: Double = 10) { self.capacity = capacity }

    /// Records the system pointer, moved by the mouse or trackpad. Kept as the fallback when the hand is not aiming.
    public func record(_ point: CGPoint, at time: Double) {
        append(point, at: time, source: .mouse)
    }

    /// Records the cursor target the gesture engine is driving, live or in preview.
    public func recordHand(_ point: CGPoint, at time: Double) {
        append(point, at: time, source: .hand)
    }

    private func append(_ point: CGPoint, at time: Double, source: PointingSource) {
        buffer.append(PointingSample(point: point, timestamp: time, source: source))
        if let first = buffer.firstIndex(where: { $0.timestamp >= time - capacity }), first > 0 { buffer.removeFirst(first) }
    }

    public func samples(from: Double, to: Double) -> [PointingSample] {
        let window = buffer.filter { $0.timestamp >= from && $0.timestamp <= to }
        let hand = window.filter { $0.source == .hand }
        guard let lastHand = hand.last else { return window }
        let mouse = window.filter { $0.source == .mouse }
        // The system pointer is sampled even while the hand is driving it, so a newer mouse timestamp alone
        // does not mean the owner took the mouse back. Treat the mouse as the input again only after the hand
        // has stopped for a moment and the mouse position is meaningfully independent of where the hand left it.
        if let lastMouse = mouse.last,
           lastMouse.timestamp - lastHand.timestamp >= 0.15,
           hypot(lastMouse.point.x - lastHand.point.x, lastMouse.point.y - lastHand.point.y) >= 60 {
            return mouse
        }
        return hand
    }
}

/// Resolves deictic words to points. A word's target is where the pointer rested around the
/// moment it was spoken: among the pointer samples from `before` seconds before the word starts
/// to `after` seconds after it ends, the steady 0.3 s stretch nearest the word (people point,
/// then speak, or speak while the hand arrives). If the pointer never held within
/// `maximumSpread` points in that window, or there are no samples, the word is unresolved and
/// the pipeline asks.
public struct DeicticResolver: Sendable {
    public var before = 0.6
    public var after = 0.4
    public var maximumSpread: CGFloat = 60
    /// "here"/"there" in a move refer to a destination; two targets closer than this are one place.
    public var minimumMove: CGFloat = 24

    public init() {}

    public func point(for word: TranscriptWord, in context: PointingContext) -> CGPoint? {
        let samples = context.samples(from: word.start - before, to: word.end + after)
        let center = (word.start + word.end) / 2
        var best: (score: Double, point: CGPoint)?
        for anchor in samples {
            let near = samples.filter { abs($0.timestamp - anchor.timestamp) <= 0.15 }
            let count = CGFloat(near.count)
            let mean = CGPoint(x: near.map(\.point.x).reduce(0, +) / count, y: near.map(\.point.y).reduce(0, +) / count)
            let spread = near.map { hypot($0.point.x - mean.x, $0.point.y - mean.y) }.max() ?? 0
            guard spread <= maximumSpread else { continue }
            let score = Double(spread) + 40 * abs(anchor.timestamp - center)
            if best == nil || score < best!.score { best = (score, mean) }
        }
        return best?.point
    }

    /// The command for a template, or nil when a deictic word could not be resolved.
    public func resolve(_ template: CommandTemplate, words: [TranscriptWord], context: PointingContext?, end: Double) -> Command? {
        func at(_ index: Int) -> CGPoint? {
            guard let context, words.indices.contains(index) else { return nil }
            return point(for: words[index], in: context)
        }
        func latest() -> CGPoint? { context?.samples(from: end - 0.5, to: end + 0.1).last?.point }
        switch template {
        case .fixed(let command): return command
        case .closeWindowAtPointer(let word): return at(word).map { .spoken(.closeWindow(at: $0)) }
        case .minimizeWindowAtPointer(let word): return at(word).map { .spoken(.minimizeWindow(at: $0)) }
        case .clickAtPointer(let word): return (word >= 0 ? at(word) : latest()).map { .click(at: $0, selectWindow: false) }
        case .scrollAtPointer(let pixels): return latest().map { .scroll(pixels, at: $0) }
        case .zoomAtPointer(let factor): return latest().map { .zoom(factor, at: $0) }
        case .rotateAtPointer(let radians): return latest().map { .rotate(radians, at: $0) }
        case .moveWindow(let from, let to):
            guard let a = at(from), let b = at(to), hypot(a.x - b.x, a.y - b.y) >= minimumMove else { return nil }
            return .spoken(.moveWindow(from: a, to: b))
        }
    }
}
