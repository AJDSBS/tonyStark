import Foundation
import Hologram

/// Measurements of rendered cues, shared by the unit tests and the scorecard.
public struct CueReport: Equatable {
    public var name: String
    public var duration: Double
    public var peak: Float
    public var clippedSamples: Int
    /// Samples where the step from the previous one is large against the cue's own peak, or where the buffer starts or ends away from zero.
    public var clicks: Int
    public var dominantHz: Double
    public var centroidHz: Double
    public var shape: [Double]
}

public enum SoundAnalysis {
    /// The largest sample-to-sample step, as a share of the peak, that still counts as a smooth waveform. A pure tone at 2.4 kHz
    /// sampled at 48 kHz steps by 0.31 of its amplitude; noise filtered around 3 kHz steps by about the same.
    public static let clickStep: Float = 0.6

    public static func report(_ cue: SoundCue, sampleRate: Double = 48_000) -> CueReport {
        let buffer = SoundSynthesizer(sampleRate: sampleRate).render(cue)
        let (left, right) = buffer.stereo(pan: 0.9)
        let samples = buffer.samples
        let peak = buffer.peak
        var clicks = 0
        if abs(samples.first ?? 0) > 0.002 * peak { clicks += 1 }
        if abs(samples.last ?? 0) > 0.002 * peak { clicks += 1 }
        for index in 1..<samples.count where abs(samples[index] - samples[index - 1]) > clickStep * peak { clicks += 1 }
        return CueReport(name: cue.kind, duration: buffer.duration, peak: max(left.map(abs).max() ?? 0, right.map(abs).max() ?? 0),
                         clippedSamples: samples.filter { abs($0) >= 0.99 }.count, clicks: clicks,
                         dominantHz: Spectrum.dominantFrequency(samples, sampleRate: sampleRate), centroidHz: Spectrum.centroid(samples, sampleRate: sampleRate),
                         shape: Spectrum.envelopeShape(samples))
    }

    /// One of each kind, at its middle parameter.
    public static let canonicalCues: [SoundCue] = [
        .confirm, .radialOpen, .tick, .select, .zoomTick(semitone: 0), .rotateTick(semitone: 0), .whoosh(direction: 1), .thud, .sweep,
        .spaceSwipe(direction: 1), .error
    ]

    /// How different two cues sound: octaves of duration and of spectral centroid, and the difference of their shapes in time.
    public static func distance(_ a: CueReport, _ b: CueReport) -> Double {
        let duration = log2(a.duration / b.duration), centroid = log2(max(20, a.centroidHz) / max(20, b.centroidHz))
        let shape = zip(a.shape, b.shape).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
        return sqrt(duration * duration + centroid * centroid + 4 * shape)
    }

    /// The least distance between any two canonical cues, with the pair.
    public static func leastDistinct(_ reports: [CueReport]) -> (distance: Double, pair: String) {
        var best = (distance: Double.infinity, pair: "")
        for (i, a) in reports.enumerated() {
            for b in reports[(i + 1)...] {
                let d = distance(a, b)
                if d < best.distance { best = (d, "\(a.name) / \(b.name)") }
            }
        }
        return best
    }
}
