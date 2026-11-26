import Foundation
import Voice

/// Keeps the last few seconds of mouth openings from the face tracker and hands them to voice, which correlates them with the
/// audio envelope. Readings are 12 a second at best; a span with none means no face was tracked.
public final class MouthActivityRecorder: LipActivityProviding {
    private var samples: [MouthSample] = []
    private let lock = NSLock()
    private let keep: Double

    public init(keepSeconds: Double = 12) { keep = keepSeconds }

    public func record(opening: Double, at time: Double) {
        guard opening.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        samples.append(MouthSample(time: time, opening: opening))
        samples.removeAll { time - $0.time > keep }
    }

    public func mouthOpening(from start: Double, to end: Double) -> [MouthSample]? {
        lock.lock(); defer { lock.unlock() }
        let span = samples.filter { $0.time >= start && $0.time <= end }
        return span.isEmpty ? nil : span
    }
}
