import Foundation
import Voice

/// Fits `ReplayDetector` weights on development corpora: L2-regularised logistic regression
/// (Newton steps) on standardised `ReplayFeatures`, live clips against loudspeaker replays, each
/// class weighted to count equally. `tonystark-bench --suite voice --fit-replay DIR,DIR,...` prints
/// the result as Swift for `ReplayDetector.standard`. Only clips labelled "dev" are used.
public enum ReplayDetectorTraining {
    public struct Sample {
        public var features: [Double]
        public var replay: Bool
        public var id: String

        public init(features: [Double], replay: Bool, id: String) { self.features = features; self.replay = replay; self.id = id }
    }

    public static let liveRoles: Set<String> = ["owner", "impostor", "hard_impostor", "enroll", "wake_negative", "cohort"]

    public static func samples(_ corpus: VoiceCorpus, devOnly: Bool = true) -> [Sample] {
        corpus.manifest.clips.compactMap { clip in
            guard !devOnly || clip.set == "dev", clip.role == "replay" || liveRoles.contains(clip.role),
                  let audio = try? corpus.audio(clip), let features = ReplayFeatures.compute(speechSpan(audio, clip)) else { return nil }
            return Sample(features: features, replay: clip.role == "replay", id: clip.id)
        }
    }

    /// The clip's speech from 0.1 s before it to 0.12 s after, the span the pipeline checks.
    public static func speechSpan(_ samples: [Float], _ clip: VoiceCorpus.Clip) -> [Float] {
        let a = max(0, Int((clip.speechStart - 0.1) * 16000)), b = min(samples.count, Int((clip.speechEnd + 0.12) * 16000))
        return a < b ? Array(samples[a..<b]) : []
    }

    public static func fit(_ samples: [Sample], l2: Double = 1.0, source: String) -> ReplayDetector {
        let d = ReplayFeatures.count
        let columns = (0..<d).map { j in Vector.meanAndDeviation(samples.map { $0.features[j] }) }
        let mean = columns.map(\.mean), deviation = columns.map { max(1e-6, $0.deviation) }
        let x = samples.map { s in [1.0] + (0..<d).map { (s.features[$0] - mean[$0]) / deviation[$0] } }
        let y = samples.map { $0.replay ? 1.0 : 0.0 }
        let replays = Double(samples.filter(\.replay).count), lives = Double(samples.count) - replays
        let weight = samples.map { $0.replay ? 0.5 / max(1, replays) : 0.5 / max(1, lives) }
        var w = [Double](repeating: 0, count: d + 1)
        for _ in 0..<50 {
            var gradient = [Double](repeating: 0, count: d + 1)
            var hessian = [[Double]](repeating: [Double](repeating: 0, count: d + 1), count: d + 1)
            for i in x.indices {
                var z = 0.0
                for j in 0...d { z += w[j] * x[i][j] }
                let p = 1 / (1 + exp(-z))
                for j in 0...d {
                    gradient[j] += weight[i] * (p - y[i]) * x[i][j]
                    for k in 0...d { hessian[j][k] += weight[i] * p * (1 - p) * x[i][j] * x[i][k] }
                }
            }
            let scale = l2 / Double(samples.count)
            for j in 1...d { gradient[j] += scale * w[j]; hessian[j][j] += scale }
            hessian[0][0] += 1e-9
            guard let step = solve(hessian, gradient) else { break }
            for j in 0...d { w[j] -= step[j] }
            if step.map(abs).max() ?? 0 < 1e-8 { break }
        }
        return ReplayDetector(mean: mean, deviation: deviation, weights: Array(w.dropFirst()), bias: w[0], source: source)
    }

    static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a, v = b
        let n = v.count
        for c in 0..<n {
            guard let pivot = (c..<n).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[pivot][c]) > 1e-12 else { return nil }
            m.swapAt(c, pivot); v.swapAt(c, pivot)
            for r in 0..<n where r != c {
                let f = m[r][c] / m[c][c]
                if f == 0 { continue }
                for k in c..<n { m[r][k] -= f * m[c][k] }
                v[r] -= f * v[c]
            }
        }
        return (0..<n).map { v[$0] / m[$0][$0] }
    }

    /// The detector as the Swift that `ReplayDetector.standard` holds.
    public static func swiftSource(_ detector: ReplayDetector) -> String {
        func list(_ v: [Double]) -> String { "[" + v.map { String(format: "%.6g", $0) }.joined(separator: ", ") + "]" }
        return """
            ReplayDetector(
                mean: \(list(detector.mean)),
                deviation: \(list(detector.deviation)),
                weights: \(list(detector.weights)),
                bias: \(String(format: "%.6g", detector.bias)),
                source: "\(detector.source)")
            """
    }
}
