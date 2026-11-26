import Foundation
import Perception

/// Notices a tremor in the aim point: a steady oscillation of a few hertz that is larger than tracker noise.
/// It high-passes the raw aim, then measures how large the residual is and how often it changes direction.
/// The result tells the cursor smoother how hard to hold the pointer.
public struct TremorEstimator {
    /// 0 for none, 1 for a strong tremor, smoothed so the setting does not flutter.
    public private(set) var level = 0.0
    /// Hand-shake amplitude in points on the reference display, and its frequency.
    public private(set) var rms = 0.0
    public private(set) var frequency = 0.0

    private var lowPass: Point?
    private var lastTime = 0.0
    private var window: [(t: Double, x: Double, y: Double)] = []

    /// Residual RMS in reference points that counts as a tremor and as a strong one; tracker noise sits well below the first.
    static let onset = 2.0, strong = 8.0

    public init() {}

    public mutating func reset() { self = TremorEstimator() }

    /// `raw` is the unfiltered aim on the reference display (points).
    public mutating func update(_ raw: Point, at now: Double) {
        guard let previous = lowPass, now > lastTime, now - lastTime < 0.3 else {
            lowPass = raw; lastTime = now; window.removeAll(); return
        }
        let dt = now - lastTime
        let alpha = 1 - exp(-dt * 2 * .pi * 1.0)
        let smooth = Point(previous.x + alpha * (raw.x - previous.x), previous.y + alpha * (raw.y - previous.y))
        lowPass = smooth; lastTime = now
        window.append((now, raw.x - smooth.x, raw.y - smooth.y))
        window.removeAll { now - $0.t > 1.0 }
        guard window.count >= 10, let first = window.first, now - first.t > 0.6 else { return }
        let span = now - first.t
        rms = sqrt(window.map { $0.x * $0.x + $0.y * $0.y }.reduce(0, +) / Double(window.count))
        func crossings(_ value: ((t: Double, x: Double, y: Double)) -> Double) -> Int {
            var count = 0
            for i in 1..<window.count where value(window[i - 1]) * value(window[i]) < 0 { count += 1 }
            return count
        }
        frequency = Double(max(crossings { $0.x }, crossings { $0.y })) / 2 / span
        // A hand drifting or flicking leaves a one-sided residual; a tremor crosses zero 3 to 12 times a second.
        let oscillating = (3.0...13.0).contains(frequency)
        let target = oscillating ? min(1, max(0, (rms - Self.onset) / (Self.strong - Self.onset))) : 0
        let rate = target > level ? 0.15 : 0.04
        level += rate * (target - level)
    }
}
