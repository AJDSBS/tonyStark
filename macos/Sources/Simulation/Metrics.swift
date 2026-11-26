import Foundation

/// Per-run measurements. All distances are display points on the 2560 × 1440 bench display.
enum Metrics {
    private static func samples(_ run: RunResult, from start: Double, to end: Double) -> [(t: Double, p: CGPoint)] {
        let epoch = run.stream.epoch
        return run.cursor.compactMap { s in
            guard let p = s.position, s.wall >= epoch + start, s.wall <= epoch + end else { return nil }
            return (s.wall - epoch, p)
        }
    }

    /// RMS distance from the mean cursor position while the hand is still.
    static func jitterRMS(_ run: RunResult) -> Double? {
        guard case .hold(let start, let end)? = run.scenario.window else { return nil }
        let s = samples(run, from: start, to: end)
        guard s.count > 10 else { return nil }
        let mx = s.map(\.p.x).reduce(0, +) / Double(s.count), my = s.map(\.p.y).reduce(0, +) / Double(s.count)
        return sqrt(s.map { pow($0.p.x - mx, 2) + pow($0.p.y - my, 2) }.reduce(0, +) / Double(s.count))
    }

    /// Truth sampled every millisecond over scenario times, for interpolation.
    private struct TruthGrid {
        let start: Double
        let points: [CGPoint?]
        init(run: RunResult, from a: Double, to b: Double) {
            start = a
            points = stride(from: a, through: b, by: 0.001).map { run.truthScreen(at: $0) }
        }
        func at(_ t: Double) -> CGPoint? {
            let f = (t - start) * 1000
            let i = Int(f.rounded(.down))
            guard i >= 0, i + 1 < points.count, let p = points[i], let q = points[i + 1] else { return nil }
            let u = f - Double(i)
            return CGPoint(x: p.x + (q.x - p.x) * u, y: p.y + (q.y - p.y) * u)
        }
        func firstCrossing(of level: Double, from a: CGPoint, direction: CGPoint, length: Double) -> Double? {
            for (i, p) in points.enumerated() {
                guard let p else { continue }
                if ((p.x - a.x) * direction.x + (p.y - a.y) * direction.y) / length >= level { return start + Double(i) / 1000 }
            }
            return nil
        }
    }

    /// Delay in milliseconds at which the truth path best matches the cursor, over a window of continuous motion.
    /// Negative values mean the cursor leads the hand.
    static func latencyMs(_ run: RunResult) -> Double? {
        guard case .motion(let start, let end)? = run.scenario.window else { return nil }
        let s = samples(run, from: start, to: end)
        guard s.count > 20 else { return nil }
        let grid = TruthGrid(run: run, from: start - 0.4, to: end + 0.05)
        var best: (lag: Double, error: Double)?
        for step in -40...250 {
            let lag = Double(step) / 1000
            var sum = 0.0, count = 0
            for (t, p) in s {
                guard let q = grid.at(t - lag) else { continue }
                sum += pow(p.x - q.x, 2) + pow(p.y - q.y, 2); count += 1
            }
            guard count > s.count / 2 else { continue }
            let error = sum / Double(count)
            if best == nil || error < best!.error { best = (lag, error) }
        }
        return best.map { $0.lag * 1000 }
    }

    struct Flick {
        var overshootPx: Double
        var overshootPercent: Double
        var lagMs: Double
        var settleMs: Double
    }

    static let settleTolerance = 8.0

    static func flick(_ run: RunResult) -> Flick? {
        guard case .flick(let start, let end, let settleEnd)? = run.scenario.window,
              let a = run.truthScreen(at: start - 0.02), let b = run.truthScreen(at: end + 0.05) else { return nil }
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > 50 else { return nil }
        let direction = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
        let s = samples(run, from: start - 0.02, to: settleEnd)
        guard s.count > 10 else { return nil }
        func progress(_ p: CGPoint) -> Double { ((p.x - a.x) * direction.x + (p.y - a.y) * direction.y) / length }
        let overshoot = max(0, (s.map { progress($0.p) }.max() ?? 0) - 1) * length
        let grid = TruthGrid(run: run, from: start - 0.02, to: end + 0.05)
        guard let truthHalf = grid.firstCrossing(of: 0.5, from: a, direction: direction, length: length) else { return nil }
        var cursorHalf: Double?
        for i in s.indices where progress(s[i].p) >= 0.5 {
            // Interpolate between display refreshes so the refresh interval does not bias the lag.
            guard i > 0 else { cursorHalf = s[i].t; break }
            let before = progress(s[i - 1].p), after = progress(s[i].p)
            cursorHalf = s[i - 1].t + (s[i].t - s[i - 1].t) * (0.5 - before) / max(1e-9, after - before)
            break
        }
        let lastOutside = s.last { hypot($0.p.x - b.x, $0.p.y - b.y) > settleTolerance }?.t
        let settle = lastOutside.map { max(0, $0 - end) } ?? 0
        return Flick(overshootPx: overshoot, overshootPercent: overshoot / length * 100,
                     lagMs: ((cursorHalf ?? settleEnd) - truthHalf) * 1000, settleMs: settle * 1000)
    }

    /// Distance between where the first click landed and where the fingertip was when the palm began to open.
    /// Nil when no click happened.
    static func clickErrorPx(_ run: RunResult) -> Double?? {
        guard case .click(let palmAt)? = run.scenario.window, let target = run.truthScreen(at: palmAt) else { return nil }
        let epoch = run.stream.epoch
        for entry in run.commands where entry.time >= epoch + palmAt {
            if case .click(let at, _) = entry.command { return .some(hypot(at.x - target.x, at.y - target.y)) }
        }
        return .some(nil)
    }
}
