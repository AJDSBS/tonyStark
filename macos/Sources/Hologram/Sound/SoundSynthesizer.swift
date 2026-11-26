import Foundation

/// A rendered cue: mono samples and how far its pan travels while it plays. Panning is applied when mixing, so one buffer
/// serves every screen position.
public struct SoundBuffer: Equatable, Sendable {
    public var sampleRate: Double
    public var samples: [Float]
    /// Total pan travel across the buffer, centred on the request's pan (a whoosh sweeps across the stereo field).
    public var panSweep: Double

    public var duration: Double { Double(samples.count) / sampleRate }
    public var peak: Float { samples.reduce(0) { max($0, abs($1)) } }

    /// Equal-power stereo for a pan from -1 (left) to 1 (right).
    public func stereo(pan: Double) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: samples.count), right = left
        for index in samples.indices {
            let gains = Self.gains(pan: pan + panSweep * (Double(index) / Double(max(1, samples.count - 1)) - 0.5))
            left[index] = samples[index] * gains.left; right[index] = samples[index] * gains.right
        }
        return (left, right)
    }

    static func gains(pan: Double) -> (left: Float, right: Float) {
        let angle = (max(-1, min(1, pan)) + 1) * .pi / 4
        return (Float(cos(angle)), Float(sin(angle)))
    }
}

/// Deterministic, asset-free sound design: additive and FM voices, exponential envelopes and filtered noise, rendered to
/// Float PCM. The same cue and sample rate always produce the same samples.
public struct SoundSynthesizer {
    public let sampleRate: Double

    public init(sampleRate: Double = 48_000) { self.sampleRate = sampleRate }

    private struct Noise {
        var state: UInt64
        mutating func next() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(Int64(bitPattern: state)) / Double(Int64.max)
        }
    }

    private struct Bandpass {
        var b0 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        mutating func tune(centre: Double, q: Double, sampleRate: Double) {
            let w = 2 * Double.pi * min(centre, sampleRate * 0.45) / sampleRate
            let alpha = sin(w) / (2 * q), a0 = 1 + alpha
            b0 = alpha / a0; b2 = -alpha / a0; a1 = -2 * cos(w) / a0; a2 = (1 - alpha) / a0
        }
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    private struct Lowpass {
        var state = 0.0
        mutating func process(_ x: Double, cutoff: Double, sampleRate: Double) -> Double {
            let a = 1 - exp(-2 * Double.pi * cutoff / sampleRate)
            state += a * (x - state)
            return state
        }
    }

    private func envelope(_ t: Double, attack: Double, tau: Double) -> Double {
        t < 0 ? 0 : min(1, t / attack) * exp(-t / tau)
    }

    private func smooth(_ x: Double) -> Double { let c = max(0, min(1, x)); return c * c * (3 - 2 * c) }

    public func render(_ cue: SoundCue) -> SoundBuffer {
        let frames = Int((cue.duration * sampleRate).rounded())
        var out = [Double](repeating: 0, count: frames)
        var panSweep = 0.0
        let tau = 2 * Double.pi
        var noise = Noise(state: 0x9E37_79B9_7F4A_7C15 ^ UInt64(cue.kind.utf8.reduce(0) { $0 &* 31 &+ UInt64($1) }))

        func sweepPhase(from f0: Double, to f1: Double, duration: Double, _ build: (Int, Double) -> Double) {
            var phase = 0.0
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let f = f0 * pow(f1 / f0, min(1, t / duration))
                phase += tau * f / sampleRate
                out[i] += build(i, phase)
            }
        }

        switch cue {
        case .confirm:
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let first = envelope(t, attack: 0.003, tau: 0.05) * (sin(tau * 880 * t) + 0.15 * sin(tau * 2640 * t))
                let second = envelope(t - 0.06, attack: 0.003, tau: 0.06) * (sin(tau * 1320 * t) + 0.12 * sin(tau * 3960 * t))
                out[i] = first + 0.8 * second
            }
        case .radialOpen:
            let duration = cue.duration
            sweepPhase(from: 300, to: 1100, duration: duration) { i, phase in
                let t = Double(i) / sampleRate
                let index = 1.6 * exp(-t / 0.12)
                let level = smooth(t / 0.03) * (1 - smooth((t - (duration - 0.07)) / 0.07))
                return level * sin(phase + index * sin(2 * phase))
            }
        case .tick:
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                out[i] = envelope(t, attack: 0.0015, tau: 0.006) * sin(tau * 2400 * t)
            }
        case .select:
            let carrier = 1046.5
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let index = 1.4 * exp(-t / 0.07)
                out[i] = envelope(t, attack: 0.002, tau: 0.09) * sin(tau * carrier * t + index * sin(tau * carrier * 1.4 * t))
            }
        case .zoomTick(let semitone):
            let f = SoundCue.frequency(semitone: semitone)
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                out[i] = envelope(t, attack: 0.002, tau: 0.012) * (sin(tau * f * t) + 0.3 * sin(tau * 2 * f * t))
            }
        case .rotateTick(let semitone):
            let f = SoundCue.frequency(semitone: semitone + 12)
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                out[i] = envelope(t, attack: 0.001, tau: 0.014) * sin(tau * f * t + 1.2 * sin(tau * f * 1.414 * t))
            }
        case .whoosh(let direction):
            panSweep = 1.2 * Double(direction)
            var filter = Bandpass()
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                filter.tune(centre: 400 * pow(8, t / cue.duration), q: 2.5, sampleRate: sampleRate)
                out[i] = filter.process(noise.next()) * smooth(t / 0.16) * (1 - smooth((t - 0.18) / (cue.duration - 0.18)))
            }
        case .thud:
            var body = Lowpass()
            var phase = 0.0
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                phase += tau * (45 + 60 * exp(-t / 0.03)) / sampleRate
                let burst = body.process(noise.next(), cutoff: 400, sampleRate: sampleRate) * envelope(t, attack: 0.001, tau: 0.02)
                out[i] = envelope(t, attack: 0.002, tau: 0.09) * sin(phase) + 0.5 * burst
            }
        case .sweep:
            var filter = Bandpass()
            var phase = 0.0
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let u = t / cue.duration
                filter.tune(centre: 3000 * pow(250.0 / 3000, u), q: 1.5, sampleRate: sampleRate)
                phase += tau * 1200 * pow(0.25, u) / sampleRate
                out[i] = (filter.process(noise.next()) + 0.9 * sin(phase)) * min(1, t / 0.008) * exp(-t / 0.14)
            }
        case .spaceSwipe(let direction):
            panSweep = 1.4 * Double(direction)
            var filter = Bandpass()
            let rising = direction >= 0
            var phase = 0.0
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let u = t / cue.duration
                filter.tune(centre: rising ? 700 * pow(3.2, u) : 2200 * pow(0.32, u), q: 3, sampleRate: sampleRate)
                phase += tau * (rising ? 500 * pow(2, u) : 1000 * pow(0.5, u)) / sampleRate
                out[i] = (filter.process(noise.next()) + 0.4 * sin(phase)) * smooth(t / 0.03) * (1 - smooth((t - 0.1) / (cue.duration - 0.1)))
            }
        case .error:
            func buzz(_ t: Double, _ f: Double) -> Double {
                sin(tau * f * t) + sin(tau * 3 * f * t) / 3 + sin(tau * 5 * f * t) / 5
            }
            for i in 0..<frames {
                let t = Double(i) / sampleRate
                let a = envelope(t, attack: 0.003, tau: 0.03) * buzz(t, 277)
                let b = envelope(t - 0.08, attack: 0.003, tau: 0.03) * buzz(t, 262)
                let c = envelope(t - 0.16, attack: 0.003, tau: 0.04) * buzz(t, 247)
                out[i] = a + b + c
            }
        }

        let fadeIn = max(1, Int(0.002 * sampleRate)), fadeOut = max(1, Int(0.008 * sampleRate))
        for i in 0..<min(fadeIn, frames) { out[i] *= Double(i) / Double(fadeIn) }
        for i in 0..<min(fadeOut, frames) { out[frames - 1 - i] *= 0.5 - 0.5 * cos(Double.pi * Double(i) / Double(fadeOut)) }
        let peak = out.reduce(0) { max($0, abs($1)) }
        let scale = peak > 0 ? Double(cue.targetPeak) / peak : 0
        return SoundBuffer(sampleRate: sampleRate, samples: out.map { Float($0 * scale) }, panSweep: panSweep)
    }
}
