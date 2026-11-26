import Foundation

/// A small deterministic generator (SplitMix64) so a scenario and seed produce the
/// same stream on every machine and every run.
public struct SeededRandom {
    private var state: UInt64
    private var spare: Double?

    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    /// An independent stream for one named purpose, so adding noise to one part of a
    /// stream never reshuffles the others.
    public func forked(_ label: String) -> SeededRandom {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in label.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        var copy = SeededRandom(seed: state ^ hash)
        _ = copy.next()
        return copy
    }

    public mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    public mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    public mutating func uniform(_ low: Double, _ high: Double) -> Double { low + (high - low) * uniform() }

    public mutating func chance(_ probability: Double) -> Bool { uniform() < probability }

    public mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(uniform() * Double(range.count)) % range.count
    }

    /// Standard normal (Box-Muller).
    public mutating func gaussian() -> Double {
        if let value = spare { spare = nil; return value }
        let u = max(uniform(), 1e-12), v = uniform()
        let radius = sqrt(-2 * log(u))
        spare = radius * sin(2 * .pi * v)
        return radius * cos(2 * .pi * v)
    }
}

/// A mean-reverting random walk, for slow sensor drift.
public struct OrnsteinUhlenbeck {
    public private(set) var value = 0.0
    public let sigma: Double
    public let tau: Double

    public init(sigma: Double, tau: Double, random: inout SeededRandom) {
        self.sigma = sigma; self.tau = tau
        value = sigma * random.gaussian()
    }

    public mutating func advance(by dt: Double, random: inout SeededRandom) {
        guard tau > 0, sigma > 0 else { return }
        let decay = exp(-dt / tau)
        value = value * decay + sigma * sqrt(1 - decay * decay) * random.gaussian()
    }
}
