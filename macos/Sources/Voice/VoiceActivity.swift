import Foundation

/// What the voice activity detector decided about the audio so far.
public enum VoiceActivityEvent: Equatable, Sendable {
    /// Speech began at `at` (the first voiced 10 ms frame).
    case speechStarted(at: Double)
    /// Speech ended at `end` (after the last voiced frame); decided `decidedAt`, once the silence was long enough.
    case speechEnded(start: Double, end: Double, decidedAt: Double)
}

public struct VoiceActivityConfig: Equatable, Sendable {
    /// A 10 ms frame is voiced when its speech-band level (30 ms average) is this far above the mean noise level.
    public var onsetMarginDB = 9.0
    /// Frames this quiet never count, whatever the noise floor.
    public var absoluteFloorDB = -65.0
    /// Voiced frames needed among the last five to start an utterance.
    public var onsetFrames = 3
    /// Silence that ends an utterance. The pipeline shortens it once the words so far already form a command.
    public var endpointSilence = 0.45
    /// Utterances shorter than this are clicks or bumps and are dropped.
    public var minimumSpeech = 0.12
    /// How fast the noise floor may rise, in dB per second, so steady noise is learned but speech is not.
    public var floorRise = 3.0

    public init() {}
}

/// A streaming energy detector on the 300–3800 Hz band. The level (30 ms average) is compared
/// with the mean noise level, which follows non-speech frames within about half a second, drops
/// at once when the room gets quieter, and creeps up slowly during speech so a noise that
/// starts mid-utterance is eventually learned.
/// It is the cheap always-on gate in front of the transcriber, and it decides the end of speech.
public struct VoiceActivityDetector {
    public var config: VoiceActivityConfig
    public private(set) var isSpeaking = false
    public private(set) var noiseFloorDB: Double?
    public private(set) var lastLevelDB = -120.0
    private let sampleRate: Double
    private let fft: FFT
    private let bandRange: ClosedRange<Int>
    private var pending: [Float] = []
    private var recentPower: [Double] = []
    private var noisePower: Double?
    private var pendingStart = 0.0
    private var recent: [Bool] = []
    private var recentStarts: [Double] = []
    private var speechStart = 0.0
    /// End of the most recent voiced frame.
    public private(set) var lastVoicedEnd = 0.0
    private var voicedTotal = 0.0

    public init(config: VoiceActivityConfig = VoiceActivityConfig(), sampleRate: Double = 16000) {
        self.config = config; self.sampleRate = sampleRate
        let hop = Int(sampleRate / 100)
        var size = 1
        while size < hop { size <<= 1 }
        fft = FFT(size: size)
        let low = Int((300 / sampleRate * Double(size)).rounded()), high = Int((3800 / sampleRate * Double(size)).rounded())
        bandRange = low...min(size / 2, high)
    }

    public var hop: Int { Int(sampleRate / 100) }

    public mutating func reset() {
        isSpeaking = false; pending.removeAll(); recent.removeAll(); recentStarts.removeAll()
    }

    public mutating func process(_ frame: AudioFrame) -> [VoiceActivityEvent] {
        if pending.isEmpty { pendingStart = frame.start }
        pending.append(contentsOf: frame.samples)
        var events: [VoiceActivityEvent] = []
        let hop = self.hop
        while pending.count >= hop {
            let chunk = Array(pending[0..<hop])
            pending.removeFirst(hop)
            let start = pendingStart
            pendingStart += Double(hop) / sampleRate
            if let event = step(chunk, start: start, end: pendingStart) { events.append(event) }
        }
        return events
    }

    private mutating func step(_ chunk: [Float], start: Double, end: Double) -> VoiceActivityEvent? {
        let power = fft.powerSpectrum(chunk)
        var band: Double = 0
        for k in bandRange { band += Double(power[k]) }
        let linear = band / Double(chunk.count * chunk.count) * 2 + 1e-12
        recentPower.append(linear)
        if recentPower.count > 3 { recentPower.removeFirst() }
        let level = 10 * log10(recentPower.reduce(0, +) / Double(recentPower.count))
        lastLevelDB = level
        let noise = noisePower ?? linear
        let floor = 10 * log10(noise)
        let voiced = level > max(config.absoluteFloorDB, floor + config.onsetMarginDB)
        let dt = end - start
        if !voiced {
            let rate = linear < noise ? 0.3 : min(1, dt / 0.4)
            noisePower = noise + (linear - noise) * rate
        } else {
            noisePower = noise * pow(10, config.floorRise * 0.25 * dt / 10)
        }
        noiseFloorDB = 10 * log10(noisePower ?? noise)
        recent.append(voiced); recentStarts.append(start)
        if recent.count > 5 { recent.removeFirst(); recentStarts.removeFirst() }

        if !isSpeaking {
            guard recent.filter({ $0 }).count >= config.onsetFrames, let first = recent.firstIndex(of: true) else { return nil }
            isSpeaking = true
            speechStart = recentStarts[first]
            lastVoicedEnd = end
            voicedTotal = Double(recent.filter { $0 }.count) / 100
            return .speechStarted(at: speechStart)
        }
        if voiced { lastVoicedEnd = end; voicedTotal += 0.01 }
        guard end - lastVoicedEnd >= config.endpointSilence else { return nil }
        isSpeaking = false
        recent.removeAll(); recentStarts.removeAll()
        guard voicedTotal >= config.minimumSpeech else { return nil }
        return .speechEnded(start: speechStart, end: lastVoicedEnd, decidedAt: end)
    }
}

/// Level, noise and clipping of a recording, for enrollment quality checks.
public struct SignalQuality: Equatable, Sendable {
    /// Mean level of the voiced frames, dBFS.
    public var speechDB: Double
    /// Level of the quietest tenth of frames, dBFS.
    public var noiseDB: Double
    public var snrDB: Double { speechDB - noiseDB }
    /// Share of samples within 0.1% of full scale.
    public var clippedFraction: Double
    public var peak: Double
    /// Seconds of voiced audio.
    public var voicedDuration: Double
    public var duration: Double

    public static func analyze(_ samples: [Float], sampleRate: Double = 16000) -> SignalQuality {
        let hop = Int(sampleRate / 100)
        let frames = samples.count / hop
        var levels: [Double] = []
        for f in 0..<frames { levels.append(Level.rmsDB(samples[f * hop..<(f + 1) * hop])) }
        let sorted = levels.sorted()
        let noise = sorted.isEmpty ? -120 : sorted[sorted.count / 10]
        let voiced = levels.filter { $0 > max(-60, noise + 12) }
        let speech = voiced.isEmpty ? noise : 10 * log10(voiced.map { pow(10, $0 / 10) }.reduce(0, +) / Double(voiced.count))
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        let clipped = samples.isEmpty ? 0 : Double(samples.filter { abs($0) >= 0.999 }.count) / Double(samples.count)
        return SignalQuality(speechDB: speech, noiseDB: noise, clippedFraction: clipped, peak: Double(peak),
                             voicedDuration: Double(voiced.count) / 100, duration: Double(samples.count) / sampleRate)
    }
}
