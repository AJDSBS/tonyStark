import Foundation

/// Spectral cues that a voice came out of a loudspeaker rather than a mouth: loudspeakers and
/// phone or laptop playback cut the lowest and highest bands, add a resonance and smear the
/// spectrum. The features are, for twelve bands: the long-term speech spectrum in dB relative to
/// the 1-2 kHz band after the noise floor (the quietest fifth of the frames) is taken off, and how
/// far the loudest frames rise above that floor in the band (a band the loudspeaker cannot
/// reproduce does not rise with the voice, however noisy the room); plus the spread of the
/// per-frame high-band level. Plain Swift DSP, so it runs anywhere.
public enum ReplayFeatures {
    public static let bands: [(low: Double, high: Double)] = [
        (50, 150), (150, 300), (300, 600), (600, 1000), (1000, 2000), (2000, 3000), (3000, 4000),
        (4000, 5000), (5000, 6000), (6000, 7000), (7000, 7600), (7600, 7950)
    ]
    static let reference = 4
    public static let names = bands.map { "band \(Int($0.low))-\(Int($0.high)) Hz" } + bands.map { "rise \(Int($0.low))-\(Int($0.high)) Hz" }
        + ["high-band spread"]
    public static var count: Int { names.count }

    /// nil when there is too little speech to judge (under about 0.4 s of loud frames).
    public static func compute(_ samples: [Float], sampleRate: Double = 16000) -> [Double]? {
        let size = 512, hop = 256
        guard sampleRate == 16000, samples.count >= size * 4 else { return nil }
        let fft = FFT(size: size)
        let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1))) }
        let edges = bands.map { (Int(($0.low / sampleRate * Double(size)).rounded()), min(size / 2, Int(($0.high / sampleRate * Double(size)).rounded()))) }
        var frames: [[Double]] = []
        var offset = 0
        var frame = [Float](repeating: 0, count: size)
        while offset + size <= samples.count {
            for i in 0..<size { frame[i] = samples[offset + i] * window[i] }
            let power = fft.powerSpectrum(frame)
            frames.append(edges.map { lo, hi in
                var sum: Double = 0
                for k in lo...max(lo, hi) { sum += Double(power[k]) }
                return sum / Double(max(1, hi - lo + 1))
            })
            offset += hop
        }
        let loudness = frames.map { $0[2] + $0[3] + $0[4] + $0[5] }
        let order = loudness.indices.sorted { loudness[$0] < loudness[$1] }
        let quiet = Array(order.prefix(max(1, order.count / 5)))
        let loud = Array(order.suffix(max(1, order.count * 2 / 5)))
        guard loud.count >= 10 else { return nil }
        func mean(_ rows: [Int], _ b: Int) -> Double { rows.reduce(0) { $0 + frames[$1][b] } / Double(rows.count) }
        let speech = bands.indices.map { b -> Double in
            let s = mean(loud, b), n = mean(quiet, b)
            return max(s - n, 0.01 * s) + 1e-12
        }
        let ref = 10 * log10(speech[reference])
        var features = speech.map { 10 * log10($0) - ref }
        features += bands.indices.map { b in 10 * log10((mean(loud, b) + 1e-12) / (mean(quiet, b) + 1e-12)) }
        let high = loud.map { i in 10 * log10(frames[i][9] + frames[i][10] + 1e-12) - 10 * log10(frames[i][reference] + 1e-12) }
        features.append(Vector.meanAndDeviation(high).deviation)
        return features
    }
}

/// A logistic-regression replay detector on `ReplayFeatures`. The weights are constants fitted on
/// the development seeds' live and loudspeaker-replayed synthetic clips (`standard`), never on the
/// held-out seeds. It answers how likely a recording is replayed, 0...1.
public struct ReplayDetector: Equatable, Sendable, Codable {
    public var mean: [Double]
    public var deviation: [Double]
    public var weights: [Double]
    public var bias: Double
    /// Where the weights came from, for logs and the scorecard.
    public var source: String

    public init(mean: [Double], deviation: [Double], weights: [Double], bias: Double, source: String) {
        self.mean = mean; self.deviation = deviation; self.weights = weights; self.bias = bias; self.source = source
    }

    /// nil when there is too little speech to judge.
    public func replayProbability(_ samples: [Float], sampleRate: Double = 16000) -> Double? {
        ReplayFeatures.compute(samples, sampleRate: sampleRate).map(probability)
    }

    public func probability(_ features: [Double]) -> Double {
        var z = bias
        for i in 0..<min(features.count, weights.count) { z += weights[i] * (features[i] - mean[i]) / max(deviation[i], 1e-9) }
        return 1 / (1 + exp(-z))
    }
}

extension ReplayDetector {
    /// Fitted by `tonystark-bench --suite voice --fit-replay` on development seeds only.
    public static let standard = ReplayDetector(
        mean: [7.16863, 13.842, 13.2246, 6.77886, 0, -9.51809, -16.1967, -26.2946, -33.3072, -34.938, -37.629, -41.7038, 23.1149, 32.2407, 38.6786, 38.0498, 33.2491, 26.2551, 19.2031, 11.6435, 8.13911, 7.93313, 8.12691, 8.04638, 10.1968],
        deviation: [9.88961, 5.65347, 4.07309, 3.2257, 1e-06, 4.21735, 7.68499, 11.6496, 13.4496, 13.7291, 13.6969, 13.4713, 22.3944, 22.2404, 21.0975, 21.1422, 20.705, 20.5679, 21.5107, 22.3578, 22.642, 23.0907, 23.1065, 22.548, 2.99854],
        weights: [-1.65228, -2.02646, 1.14779, -0.226911, 0, 0.423799, -0.270165, 0.401645, 1.94956, 2.97885, -1.71893, -2.72642, -3.86982, 3.73059, 1.8133, -2.29535, -0.297823, 0.582927, 0.934777, -3.47429, -1.15843, 1.16575, 1.55516, 1.78667, -2.3219],
        bias: -5.92013,
        source: "logistic regression on development seeds 0, 4, 5, 6, 7, 8, 9: 3171 live, 126 replayed clips")
}

/// What the liveness checks saw for one utterance.
public struct LivenessEvidence: Equatable, Sendable {
    /// From `ReplayDetector`; nil when it did not run or there was too little speech.
    public var replayProbability: Double?
    /// From `LipSync`; nil when no lip provider is installed or no face was tracked.
    public var lipSync: LipSyncResult?

    public init(replayProbability: Double? = nil, lipSync: LipSyncResult? = nil) {
        self.replayProbability = replayProbability; self.lipSync = lipSync
    }

    public static let none = LivenessEvidence()
}

public enum LivenessDecision: Equatable, Sendable {
    case live
    /// Nothing was measured, so liveness neither helped nor hurt.
    case notChecked
    case suspectedReplay(LivenessReason)
}

extension LivenessDecision {
    public var isSuspectedReplay: Bool { if case .suspectedReplay = self { return true } else { return false } }
}

public enum LivenessReason: String, Equatable, Sendable {
    /// The spectrum is that of a loudspeaker.
    case loudspeaker
    /// A face is in view but its mouth did not move with the speech.
    case lipsNotMoving
    /// The spectrum looks somewhat like a loudspeaker and the lips could not vouch for it.
    case loudspeakerUnconfirmed
}

/// How the replay detector and lip sync combine. Presence and the voice match are still required
/// as before; liveness only ever removes a command, it never lets one through.
///
/// | Replay probability | Lips synced | Lips inconclusive or not measured | Lips not moving with the speech |
/// | --- | --- | --- | --- |
/// | ≥ `rejectAbove` | rejected | rejected | rejected |
/// | ≥ `suspectAbove` | allowed | rejected | rejected |
/// | below | allowed | allowed | rejected (strict modes only) |
public struct LivenessPolicy: Equatable, Sendable {
    public var enabled = true
    /// On the development seeds' live clips, the 99.9th percentile of the replay probability.
    public var rejectAbove = 0.99
    /// The 99.5th percentile there: half a percent of live speech without lip readings is refused.
    public var suspectAbove = 0.93
    public var lipSync = LipSyncPolicy()

    public init() {}

    public func evaluate(_ evidence: LivenessEvidence, mode: PresencePolicy.Mode) -> LivenessDecision {
        guard enabled else { return .notChecked }
        let lips = mode == .voiceOnly ? nil : evidence.lipSync?.verdict
        if let p = evidence.replayProbability {
            if p >= rejectAbove { return .suspectedReplay(.loudspeaker) }
            if p >= suspectAbove, lips != .synced { return .suspectedReplay(lips == .unsynced ? .lipsNotMoving : .loudspeakerUnconfirmed) }
        }
        if lips == .unsynced { return .suspectedReplay(.lipsNotMoving) }
        return evidence.replayProbability == nil && lips == nil ? .notChecked : .live
    }
}
