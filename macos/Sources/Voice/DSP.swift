import Foundation

/// An in-place radix-2 FFT with precomputed twiddles, enough for speech features on any host.
public struct FFT {
    public let size: Int
    private let cosines: [Float]
    private let sines: [Float]
    private let reversed: [Int]

    public init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        cosines = (0..<size / 2).map { Float(cos(-2 * Double.pi * Double($0) / Double(size))) }
        sines = (0..<size / 2).map { Float(sin(-2 * Double.pi * Double($0) / Double(size))) }
        let bits = size.trailingZeroBitCount
        reversed = (0..<size).map { i in
            var r = 0, v = i
            for _ in 0..<bits { r = (r << 1) | (v & 1); v >>= 1 }
            return r
        }
    }

    /// |X(k)|² for k in 0...size/2 of a real frame, zero-padded or truncated to `size`.
    public func powerSpectrum(_ frame: [Float]) -> [Float] {
        var re = [Float](repeating: 0, count: size), im = [Float](repeating: 0, count: size)
        for i in 0..<min(size, frame.count) { re[reversed[i]] = frame[i] }
        var length = 2
        while length <= size {
            let half = length / 2, step = size / length
            var start = 0
            while start < size {
                for k in 0..<half {
                    let wr = cosines[k * step], wi = sines[k * step]
                    let a = start + k, b = a + half
                    let tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
                start += length
            }
            length <<= 1
        }
        return (0...size / 2).map { re[$0] * re[$0] + im[$0] * im[$0] }
    }
}

/// Triangular filters evenly spaced on the mel scale.
public struct MelFilterbank {
    public let bands: Int
    private let filters: [(first: Int, weights: [Float])]

    public init(bands: Int, fftSize: Int, sampleRate: Double, low: Double = 60, high: Double = 7600) {
        self.bands = bands
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let melLow = mel(low), melStep = (mel(high) - mel(low)) / Double(bands + 1)
        let binsPerHz = Double(fftSize) / sampleRate
        let points: [Double] = (0...bands + 1).map { (i: Int) -> Double in hz(melLow + melStep * Double(i)) * binsPerHz }
        var made: [(first: Int, weights: [Float])] = []
        for b in 0..<bands {
            let l = points[b], c = points[b + 1], r = points[b + 2]
            let first = Int(l.rounded(.up)), last = min(fftSize / 2, Int(r.rounded(.down)))
            var weights: [Float] = []
            if first <= last {
                for k in first...last {
                    let x = Double(k)
                    let rising = (x - l) / max(c - l, 1e-9), falling = (r - x) / max(r - c, 1e-9)
                    weights.append(Float(max(0, min(rising, falling))))
                }
            }
            made.append((first, weights))
        }
        filters = made
    }

    public func apply(_ power: [Float]) -> [Float] {
        filters.map { filter in
            var sum: Float = 0
            for (i, w) in filter.weights.enumerated() where filter.first + i < power.count { sum += w * power[filter.first + i] }
            return sum
        }
    }
}

/// Log-mel and cepstral features on 25 ms Hamming frames every 10 ms.
public struct SpeechFeatures {
    public let sampleRate: Double
    public let frameLength: Int
    public let hop: Int
    private let fft: FFT
    private let window: [Float]
    private let mel: MelFilterbank
    private let dct: [[Float]]

    public init(sampleRate: Double = 16000, melBands: Int = 40, cepstra: Int = 20) {
        self.sampleRate = sampleRate
        let length = Int(0.025 * sampleRate)
        frameLength = length; hop = Int(0.010 * sampleRate)
        var size = 1
        while size < length { size <<= 1 }
        fft = FFT(size: size)
        window = (0..<length).map { Float(0.54 - 0.46 * cos(2 * Double.pi * Double($0) / Double(length - 1))) }
        mel = MelFilterbank(bands: melBands, fftSize: size, sampleRate: sampleRate)
        dct = (0..<cepstra).map { k in
            (0..<melBands).map { n in
                Float(cos(Double.pi * Double(k) * (Double(n) + 0.5) / Double(melBands)) * sqrt((k == 0 ? 1 : 2) / Double(melBands)))
            }
        }
    }

    public var melBands: Int { mel.bands }

    /// One row per frame: log mel energies and the frame's log energy.
    public func logMel(_ samples: [Float]) -> (logMel: [[Float]], logEnergy: [Float]) {
        guard samples.count >= frameLength else { return ([], []) }
        var emphasized = samples
        for i in stride(from: samples.count - 1, to: 0, by: -1) { emphasized[i] = samples[i] - 0.97 * samples[i - 1] }
        let count = 1 + (samples.count - frameLength) / hop
        var rows: [[Float]] = [], energies: [Float] = []
        rows.reserveCapacity(count); energies.reserveCapacity(count)
        var frame = [Float](repeating: 0, count: frameLength)
        for f in 0..<count {
            let offset = f * hop
            for i in 0..<frameLength { frame[i] = emphasized[offset + i] * window[i] }
            let power = fft.powerSpectrum(frame)
            energies.append(log(power.reduce(0, +) + 1e-10))
            rows.append(mel.apply(power).map { log($0 + 1e-10) })
        }
        return (rows, energies)
    }

    /// Cepstral coefficients 1..<cepstra of each log-mel row (c0 left out, it is loudness).
    public func cepstra(_ logMel: [[Float]]) -> [[Float]] {
        logMel.map { row in
            (1..<dct.count).map { k in
                var sum: Float = 0
                for n in 0..<row.count { sum += dct[k][n] * row[n] }
                return sum
            }
        }
    }
}

/// Small helpers on dB and vectors used across Voice.
public enum Level {
    public static func rmsDB(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return -120 }
        var sum: Double = 0
        for s in samples { sum += Double(s) * Double(s) }
        return 10 * log10(sum / Double(samples.count) + 1e-12)
    }
}
