import Foundation

/// Just enough spectral analysis to describe a rendered cue: a radix-2 FFT and what can be read off it.
public enum Spectrum {
    /// Magnitudes of the first half of the spectrum of `samples` (Hann-windowed, zero-padded to a power of two), and the bin width in Hz.
    public static func magnitudes(_ samples: [Float], sampleRate: Double) -> (bins: [Double], binWidth: Double) {
        var size = 1024
        while size < samples.count { size *= 2 }
        var real = [Double](repeating: 0, count: size), imaginary = real
        let count = samples.count
        for i in 0..<count { real[i] = Double(samples[i]) * (0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(max(1, count - 1)))) }
        var j = 0
        for i in 1..<size {
            var bit = size >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { real.swapAt(i, j); imaginary.swapAt(i, j) }
        }
        var length = 2
        while length <= size {
            let angle = -2 * Double.pi / Double(length)
            for start in stride(from: 0, to: size, by: length) {
                for k in 0..<length / 2 {
                    let wr = cos(angle * Double(k)), wi = sin(angle * Double(k))
                    let a = start + k, b = start + k + length / 2
                    let tr = real[b] * wr - imaginary[b] * wi, ti = real[b] * wi + imaginary[b] * wr
                    real[b] = real[a] - tr; imaginary[b] = imaginary[a] - ti
                    real[a] += tr; imaginary[a] += ti
                }
            }
            length *= 2
        }
        return ((0..<size / 2).map { hypot(real[$0], imaginary[$0]) }, sampleRate / Double(size))
    }

    /// The loudest frequency in Hz, refined by parabolic interpolation, ignoring everything below `floor` Hz.
    public static func dominantFrequency(_ samples: [Float], sampleRate: Double, floor: Double = 20) -> Double {
        let (bins, width) = magnitudes(samples, sampleRate: sampleRate)
        let first = max(1, Int(floor / width))
        guard let peak = (first..<bins.count - 1).max(by: { bins[$0] < bins[$1] }) else { return 0 }
        let a = bins[peak - 1], b = bins[peak], c = bins[peak + 1]
        let denominator = a - 2 * b + c
        let shift = denominator == 0 ? 0 : 0.5 * (a - c) / denominator
        return (Double(peak) + shift) * width
    }

    /// The magnitude-weighted mean frequency in Hz.
    public static func centroid(_ samples: [Float], sampleRate: Double) -> Double {
        let (bins, width) = magnitudes(samples, sampleRate: sampleRate)
        let total = bins.reduce(0, +)
        guard total > 0 else { return 0 }
        return bins.enumerated().reduce(0) { $0 + Double($1.offset) * width * $1.element } / total
    }

    /// Loudness over `slices` equal parts of the buffer, scaled to sum to 1: the cue's shape in time.
    public static func envelopeShape(_ samples: [Float], slices: Int = 8) -> [Double] {
        let size = max(1, samples.count / slices)
        let energy = (0..<slices).map { slice -> Double in
            let part = samples[min(samples.count, slice * size)..<min(samples.count, (slice + 1) * size)]
            return sqrt(part.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, part.count)))
        }
        let total = energy.reduce(0, +)
        return total > 0 ? energy.map { $0 / total } : energy
    }
}
