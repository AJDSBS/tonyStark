import Foundation

/// A value sampled over the last few moments, for asking how fast it is changing. The Stark gestures use it to tell
/// "the hand has stopped" from "the hand is still on its way", which a single frame cannot say.
struct RecentSeries {
    private var samples: [(time: Double, value: Double)] = []
    let window: Double

    init(window: Double) { self.window = window }

    mutating func add(_ value: Double, at time: Double) {
        samples.append((time, value))
        while let first = samples.first, time - first.time > window { samples.removeFirst() }
    }

    mutating func clear() { samples.removeAll(keepingCapacity: true) }

    /// How far the samples range, or nil until they cover `minSpan` seconds. A hand that has stopped ranges little; one that
    /// has just turned round ranges widely even where its average slope is zero.
    func spread(minSpan: Double) -> Double? {
        guard samples.count >= 3, let first = samples.first, let last = samples.last, last.time - first.time >= minSpan else { return nil }
        let values = samples.map(\.value)
        return (values.max() ?? 0) - (values.min() ?? 0)
    }

    /// Least-squares change per second, or nil until the samples cover `minSpan` seconds.
    func slope(minSpan: Double) -> Double? {
        guard samples.count >= 3, let first = samples.first, let last = samples.last, last.time - first.time >= minSpan else { return nil }
        let n = Double(samples.count)
        let meanT = samples.reduce(0) { $0 + $1.time } / n, meanV = samples.reduce(0) { $0 + $1.value } / n
        var covariance = 0.0, variance = 0.0
        for sample in samples {
            covariance += (sample.time - meanT) * (sample.value - meanV)
            variance += (sample.time - meanT) * (sample.time - meanT)
        }
        return variance > 0 ? covariance / variance : nil
    }
}
