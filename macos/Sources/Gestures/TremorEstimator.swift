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
    private var window: [(t: Double, x: Double, y: Double, speed: Double)] = []

    /// Residual RMS in reference points that counts as a tremor and as a strong one; tracker noise sits well below the first.
    static let onset = 3.0, strong = 9.0
    /// Speed of the slow part of the aim, in reference points per second, above which the hand is travelling rather than holding.
    static let movingSpeed = 200.0
    /// How many times the strongest frequency's power must exceed the middle one's for the residual to count as a shake.
    static let peakToTypical = 14.0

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
        window.append((now, raw.x - smooth.x, raw.y - smooth.y, hypot(smooth.x - previous.x, smooth.y - previous.y) / dt))
        window.removeAll { now - $0.t > 1.0 }
        guard window.count >= 10, let first = window.first, now - first.t > 0.6 else { return }
        // Judge the shake only while the hand is holding: moving on purpose leaves a residual that a tremor test cannot tell apart.
        guard window.allSatisfy({ $0.speed < Self.movingSpeed }) else { return }
        // Each axis is judged on its own: an intentional movement along one axis leaves a large, slowly changing
        // residual there that says nothing about the other, and must not lend its size to the other's noise.
        func judge(_ value: ((t: Double, x: Double, y: Double, speed: Double)) -> Double) -> (rms: Double, frequency: Double, target: Double) {
            let mean = window.map(value).reduce(0, +) / Double(window.count)
            let rms = sqrt(window.map { pow(value($0) - mean, 2) }.reduce(0, +) / Double(window.count))
            guard rms > Self.onset else { return (rms, 0, 0) }
            // A tremor puts its energy in one or two frequencies between 3 and 12 Hz; tracker noise spreads it evenly. The
            // strongest frequency must stand well clear of the typical one before the shake is believed.
            let powers: [(frequency: Double, power: Double)] = (3...12).map { hz in
                let w = 2 * Double.pi * Double(hz)
                let c = window.reduce(0) { $0 + (value($1) - mean) * cos(w * $1.t) }, q = window.reduce(0) { $0 + (value($1) - mean) * sin(w * $1.t) }
                return (Double(hz), c * c + q * q)
            }
            let peak = powers.max { $0.power < $1.power }!
            let typical = powers.map(\.power).sorted()[powers.count / 2]
            guard peak.power > Self.peakToTypical * typical else { return (rms, peak.frequency, 0) }
            return (rms, peak.frequency, min(1, max(0, (rms - Self.onset) / (Self.strong - Self.onset))))
        }
        let axes = [judge { $0.x }, judge { $0.y }]
        let best = axes.max { $0.target < $1.target } ?? axes[0]
        rms = best.rms; frequency = best.frequency
        let rate = best.target > level ? 0.15 : 0.04
        level += rate * (best.target - level)
    }
}
