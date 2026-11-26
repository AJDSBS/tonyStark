import Foundation
import Simulation
import Voice

/// Harmonic "speech" for unit tests: a buzz at `f0` shaped by two formants and chopped into
/// syllables, so it has a voice-like spectrum, level and rhythm without any TTS.
public enum SyntheticSpeech {
    public static func voice(f0: Double, formants: (Double, Double) = (600, 1500), duration: Double, level: Double = 0.1,
                             sampleRate: Double = 16000, seed: UInt64 = 1) -> [Float] {
        var random = SeededRandom(seed: seed)
        let count = Int(duration * sampleRate)
        var out = [Float](repeating: 0, count: count)
        let syllable = 0.22
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let vibrato = 1 + 0.02 * sin(2 * Double.pi * 5 * t)
            phase += 2 * Double.pi * f0 * vibrato / sampleRate
            var s = 0.0
            var k = 1.0
            while k * f0 < 4000 {
                let f = k * f0
                let gain = 1 / (1 + pow((f - formants.0) / 150, 2)) + 0.6 / (1 + pow((f - formants.1) / 200, 2)) + 0.05
                s += gain * sin(k * phase)
                k += 1
            }
            let position = t.truncatingRemainder(dividingBy: syllable) / syllable
            let envelope = sin(Double.pi * min(1, position * 1.15))
            out[i] = Float(s * max(0, envelope) * level * 0.3 + 0.002 * random.gaussian())
        }
        return out
    }

    public static func silence(_ duration: Double, noise: Double = 0.001, sampleRate: Double = 16000, seed: UInt64 = 2) -> [Float] {
        var random = SeededRandom(seed: seed)
        return (0..<Int(duration * sampleRate)).map { _ in Float(noise * random.gaussian()) }
    }
}
