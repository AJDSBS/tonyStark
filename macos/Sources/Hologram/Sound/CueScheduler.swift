import Foundation

/// Why a request produced no sound.
public enum CueDrop: Equatable, Sendable {
    /// The same kind of cue started a moment ago.
    case tooSoon
    /// A bigger sound is playing and a tick would only muddy it.
    case ducked
    /// Too many cues started in the last second.
    case rateLimited
    /// Every voice is in use.
    case busy
}

public struct SoundVoice: Equatable, Sendable {
    public var cue: SoundCue
    public var buffer: SoundBuffer
    public var pan: Double
    public var gain: Float
    public var position = 0

    public init(cue: SoundCue, buffer: SoundBuffer, pan: Double, gain: Float) {
        self.cue = cue; self.buffer = buffer; self.pan = pan; self.gain = gain
    }
}

public enum CueDecision: Equatable, Sendable {
    case play(SoundVoice)
    case dropped(CueDrop)
}

/// Decides which requests become sounds so a burst of events never stacks into noise: a per-kind minimum interval, a cap on
/// starts per second, a limit on simultaneous voices, ticks that give way to larger sounds, and quieter small sounds
/// while a large one plays. Errors and selections may exceed the caps by one voice and four starts.
public struct CueScheduler {
    public var sampleRate: Double
    public var maximumStartsPerSecond = 12
    public var maximumVoices = 4
    public var duckedGain: Float = 0.6

    private var synthesizer: SoundSynthesizer
    private var cache: [SoundCue: SoundBuffer] = [:]
    private var starts: [Double] = []
    private var lastStart: [String: Double] = [:]
    private var active: [(cue: SoundCue, end: Double)] = []

    public init(sampleRate: Double = 48_000) {
        self.sampleRate = sampleRate; synthesizer = SoundSynthesizer(sampleRate: sampleRate)
    }

    public mutating func schedule(_ request: SoundRequest, at time: Double) -> CueDecision {
        let cue = request.cue
        starts.removeAll { time - $0 >= 1 }
        active.removeAll { $0.end <= time }
        if let last = lastStart[cue.kind], time - last < cue.minimumInterval { return .dropped(.tooSoon) }
        let important = cue.priority >= 4
        if cue.priority == 1, active.contains(where: { $0.cue.priority >= 3 }) { return .dropped(.ducked) }
        if starts.count >= maximumStartsPerSecond + (important ? 4 : 0) { return .dropped(.rateLimited) }
        if active.count >= maximumVoices + (important ? 1 : 0) { return .dropped(.busy) }
        let buffer: SoundBuffer
        if let cached = cache[cue] { buffer = cached } else { buffer = synthesizer.render(cue); cache[cue] = buffer }
        let ducked = cue.priority < 3 && active.contains { $0.cue.priority >= 3 }
        starts.append(time); lastStart[cue.kind] = time; active.append((cue, time + buffer.duration))
        return .play(SoundVoice(cue: cue, buffer: buffer, pan: request.pan, gain: ducked ? duckedGain : 1))
    }

    /// Renders every cue the hologram uses ahead of time, so the first tick of a zoom costs a dictionary lookup, not a synthesis.
    public mutating func warm() {
        let cues: [SoundCue] = [.confirm, .radialOpen, .tick, .select, .thud, .sweep, .error, .whoosh(direction: -1), .whoosh(direction: 0), .whoosh(direction: 1),
                                .spaceSwipe(direction: -1), .spaceSwipe(direction: 1)]
            + (-12...12).map { SoundCue.zoomTick(semitone: $0) } + (-12...12).map { SoundCue.rotateTick(semitone: $0) }
        for cue in cues where cache[cue] == nil { cache[cue] = synthesizer.render(cue) }
    }

    public mutating func reset() { starts.removeAll(); lastStart.removeAll(); active.removeAll() }
}

/// Sums voices into stereo blocks with a soft limiter, so any burst stays under full scale. The audio engine's render
/// callback calls `render`; everything else is called from the thread that owns the mixer.
public struct CueMixer: Sendable {
    public private(set) var voices: [SoundVoice] = []
    public static let limiterKnee: Float = 0.8

    public init() {}

    public mutating func add(_ voice: SoundVoice) { voices.append(voice) }

    public mutating func render(into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        for i in 0..<frames { left[i] = 0; right[i] = 0 }
        for index in voices.indices {
            let buffer = voices[index].buffer, count = buffer.samples.count
            let sweep = buffer.panSweep, pan = voices[index].pan, gain = voices[index].gain
            var position = voices[index].position
            var i = 0
            while i < frames, position < count {
                let gains = SoundBuffer.gains(pan: pan + sweep * (Double(position) / Double(max(1, count - 1)) - 0.5))
                let sample = buffer.samples[position] * gain
                left[i] += sample * gains.left; right[i] += sample * gains.right
                position += 1; i += 1
            }
            voices[index].position = position
        }
        voices.removeAll { $0.position >= $0.buffer.samples.count }
        for i in 0..<frames { left[i] = Self.limit(left[i]); right[i] = Self.limit(right[i]) }
    }

    /// Linear below the knee, then a smooth approach to 0.98.
    static func limit(_ x: Float) -> Float {
        let magnitude = abs(x)
        guard magnitude > limiterKnee else { return x }
        let room: Float = 0.98 - limiterKnee
        return (x < 0 ? -1 : 1) * (limiterKnee + room * tanh((magnitude - limiterKnee) / room))
    }

    public mutating func render(frames: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
            render(into: l.baseAddress!, r.baseAddress!, frames: frames)
        } }
        return (left, right)
    }
}
