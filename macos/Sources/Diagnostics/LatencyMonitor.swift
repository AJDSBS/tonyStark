import Foundation

public struct Percentiles: Equatable {
    public let p50: Double
    public let p95: Double
}

public struct LatencySnapshot: Equatable {
    public var fps: Double
    public var frames: Int
    public var inference: Percentiles?
    public var gesture: Percentiles?
    public var queueing: Percentiles?
    /// Capture to dispatched action, for frames that produced a command.
    public var motionToAction: Percentiles?
    public var actionSamples: Int

    /// Fixed-width lines for the debug overlay.
    public var overlayLines: [String] {
        func row(_ label: String, _ p: Percentiles?, _ suffix: String = "") -> String {
            let padded = label.padding(toLength: 14, withPad: " ", startingAt: 0)
            guard let p else { return padded + "–" }
            return padded + String(format: "p50 %5.1f  p95 %5.1f ms", p.p50 * 1000, p.p95 * 1000) + suffix
        }
        return [
            String(format: "%.1f fps · %d frames", fps, frames),
            row("motion→action", motionToAction, "  n=\(actionSamples)"),
            row("inference", inference),
            row("queue", queueing),
            row("gesture", gesture)
        ]
    }

    public var summary: String {
        func ms(_ p: Percentiles?) -> String {
            p.map { String(format: "%.1f/%.1f", $0.p50 * 1000, $0.p95 * 1000) } ?? "–"
        }
        let rate = String(format: "%.1f", fps)
        return "\(rate) fps · motion→action p50/p95 \(ms(motionToAction)) ms (n=\(actionSamples)) · inference \(ms(inference)) · queue \(ms(queueing)) · gesture \(ms(gesture))"
    }
}

/// Rolling window of frame timings. Safe to feed from the camera queue and read from the UI.
public final class LatencyMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let window: Double
    private var timings: [FrameTiming] = []

    /// `window` is the number of seconds of frames the percentiles and fps cover.
    public init(window: Double = 10) { self.window = window }

    public func record(_ timing: FrameTiming) {
        lock.lock(); defer { lock.unlock() }
        timings.append(timing)
        let cutoff = timing.captured - window
        if let first = timings.firstIndex(where: { $0.captured >= cutoff }), first > 0 {
            timings.removeFirst(first)
        }
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        timings.removeAll()
    }

    public func snapshot() -> LatencySnapshot {
        lock.lock(); let frames = timings; lock.unlock()
        var fps = 0.0
        if frames.count > 1, let first = frames.first, let last = frames.last, last.captured > first.captured {
            fps = Double(frames.count - 1) / (last.captured - first.captured)
        }
        return LatencySnapshot(
            fps: fps, frames: frames.count,
            inference: Self.percentiles(frames.compactMap(\.inference)),
            gesture: Self.percentiles(frames.compactMap(\.gesture)),
            queueing: Self.percentiles(frames.compactMap(\.queueing)),
            motionToAction: Self.percentiles(frames.compactMap(\.motionToAction)),
            actionSamples: frames.compactMap(\.motionToAction).count)
    }

    /// Nearest-rank percentiles, so a reported value is always one that was measured.
    static func percentiles(_ values: [Double]) -> Percentiles? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        func rank(_ q: Double) -> Double { sorted[max(0, Int((q * Double(sorted.count)).rounded(.up)) - 1)] }
        return Percentiles(p50: rank(0.5), p95: rank(0.95))
    }
}
