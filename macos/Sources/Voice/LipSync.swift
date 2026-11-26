import Foundation

/// One reading of how far the mouth is open, from the face tracker's landmarks.
public struct MouthSample: Equatable, Sendable {
    /// Seconds on the pipeline clock, when the camera frame was captured.
    public var time: Double
    /// Lip gap over mouth width: about 0 closed, 0.3 to 0.6 wide open while speaking.
    public var opening: Double

    public init(time: Double, opening: Double) { self.time = time; self.opening = opening }
}

/// Mouth movement over a span of time, for checking that the face in view is the one speaking.
/// The app adapts the face tracker's landmarks (Perception) to it.
public protocol LipActivityProviding: AnyObject {
    /// Every mouth reading captured between `start` and `end`, oldest first, or nil when no face
    /// was tracked over that span.
    func mouthOpening(from start: Double, to end: Double) -> [MouthSample]?
}

public struct LipSyncPolicy: Equatable, Sendable {
    /// Lags searched between the mouth and the sound, both ways: video and audio clocks drift, and
    /// the mouth opens slightly before the sound starts.
    public var maximumLag = 0.15
    public var lagStep = 0.01
    /// Fewer readings than this over the utterance says nothing either way.
    public var minimumSamples = 10
    /// A mouth whose smoothed opening varies less than this (standard deviation) is still,
    /// whatever it correlates with.
    public var minimumMovement = 0.05
    /// Correlation between mouth opening and the speech envelope at or above which the lips are in sync.
    public var syncedCorrelation = 0.45
    /// Below this, with the mouth readings there, the face in view is not the one speaking.
    public var unsyncedCorrelation = 0.2

    public init() {}
}

public struct LipSyncResult: Equatable, Sendable {
    public enum Verdict: String, Equatable, Sendable {
        /// The mouth moved with the speech.
        case synced
        /// A face was tracked but its mouth did not move with the speech: still, or saying something else.
        case unsynced
        /// Between the two, or too few readings to tell.
        case inconclusive
    }

    public var verdict: Verdict
    /// Best Pearson correlation over the lag search, -1...1; 0 when it could not be computed.
    public var correlation: Double
    /// Mouth time minus sound time at the best correlation, in seconds.
    public var lag: Double
    public var samples: Int
    public var movement: Double

    public init(verdict: Verdict, correlation: Double, lag: Double, samples: Int, movement: Double) {
        self.verdict = verdict; self.correlation = correlation; self.lag = lag; self.samples = samples; self.movement = movement
    }
}

/// Compares the speech envelope of an utterance with the mouth opening over the same time. A
/// recording played while the owner sits in view sounds right but the mouth does not follow it.
public enum LipSync {
    /// The 300-3800 Hz energy envelope in dB, one value per 10 ms frame starting at `start`.
    public static func envelope(_ samples: [Float], sampleRate: Double, start: Double) -> (times: [Double], level: [Double]) {
        let hop = Int(sampleRate / 100), frame = 2 * hop
        var size = 1
        while size < frame { size <<= 1 }
        let fft = FFT(size: size)
        let low = Int((300 / sampleRate * Double(size)).rounded()), high = min(size / 2, Int((3800 / sampleRate * Double(size)).rounded()))
        var times: [Double] = [], level: [Double] = []
        var offset = 0
        while offset + frame <= samples.count {
            let power = fft.powerSpectrum(Array(samples[offset..<offset + frame]))
            var sum: Double = 0
            for k in low...high { sum += Double(power[k]) }
            times.append(start + (Double(offset) + Double(frame) / 2) / sampleRate)
            level.append(10 * log10(sum + 1e-10))
            offset += hop
        }
        return (times, level)
    }

    /// Scores `mouth` against the speech in `samples` (which begin at `start` on the pipeline clock).
    public static func score(audio samples: [Float], sampleRate: Double, start: Double, mouth: [MouthSample],
                             policy: LipSyncPolicy = LipSyncPolicy()) -> LipSyncResult {
        let env = envelope(samples, sampleRate: sampleRate, start: start)
        guard let first = env.times.first, let last = env.times.last, let peak = env.level.max() else {
            return LipSyncResult(verdict: .inconclusive, correlation: 0, lag: 0, samples: 0, movement: 0)
        }
        let floor = peak - 45
        let speech = env.level.map { max($0, floor) }
        let smoothed = speech.indices.map { i -> Double in
            let range = max(0, i - 3)...min(speech.count - 1, i + 3)
            return range.reduce(0) { $0 + speech[$1] } / Double(range.count)
        }
        let inSpan = mouth.filter { $0.time >= first - policy.maximumLag && $0.time <= last + policy.maximumLag }
        let readings = inSpan.indices.map { i -> MouthSample in
            let range = max(0, i - 1)...min(inSpan.count - 1, i + 1)
            return MouthSample(time: inSpan[i].time, opening: range.reduce(0) { $0 + inSpan[$1].opening } / Double(range.count))
        }
        let movement = Vector.meanAndDeviation(readings.map(\.opening)).deviation
        guard readings.count >= policy.minimumSamples else {
            return LipSyncResult(verdict: .inconclusive, correlation: 0, lag: 0, samples: readings.count, movement: movement)
        }
        func level(at time: Double) -> Double? {
            guard time >= first, time <= last else { return nil }
            let x = (time - first) * 100
            let i = min(smoothed.count - 1, Int(x)), j = min(smoothed.count - 1, i + 1)
            let f = x - Double(i)
            return smoothed[i] * (1 - f) + smoothed[j] * f
        }
        var best = (correlation: -1.0, lag: 0.0)
        var lag = -policy.maximumLag
        while lag <= policy.maximumLag + 1e-9 {
            var a: [Double] = [], b: [Double] = []
            for r in readings { if let l = level(at: r.time - lag) { a.append(r.opening); b.append(l) } }
            if a.count >= policy.minimumSamples, let c = pearson(a, b), c > best.correlation { best = (c, lag) }
            lag += policy.lagStep
        }
        let correlation = max(-1, best.correlation)
        let verdict: LipSyncResult.Verdict
        if movement < policy.minimumMovement || correlation < policy.unsyncedCorrelation { verdict = .unsynced }
        else if correlation >= policy.syncedCorrelation { verdict = .synced }
        else { verdict = .inconclusive }
        return LipSyncResult(verdict: verdict, correlation: correlation, lag: best.lag, samples: readings.count, movement: movement)
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double? {
        let x = Vector.meanAndDeviation(a), y = Vector.meanAndDeviation(b)
        guard x.deviation > 1e-9, y.deviation > 1e-9 else { return nil }
        var sum = 0.0
        for i in a.indices { sum += (a[i] - x.mean) * (b[i] - y.mean) }
        return sum / Double(a.count) / (x.deviation * y.deviation)
    }
}
