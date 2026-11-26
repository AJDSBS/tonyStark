import Foundation
import Intent
import Perception
import Voice
import VoiceSimulation

/// A toy speaker embedder for tests: a bump at the voice's pitch on a log-frequency axis, so
/// voices at different pitches are different "speakers".
final class PitchEmbedder: SpeakerEmbedder {
    let modelID = "test-pitch"
    let dimension = 24

    func embed(_ samples: [Float], sampleRate: Double) -> [Float]? {
        guard let f0 = Self.pitch(samples, sampleRate: sampleRate) else { return nil }
        return Self.bump(f0)
    }

    static func bump(_ f0: Double, dimension: Int = 24) -> [Float] {
        let position = log2(f0 / 60) * 6
        return Vector.normalized((0..<dimension).map { Float(exp(-pow(Double($0) - position, 2) / 0.8)) + 0.01 })
    }

    static func pitch(_ samples: [Float], sampleRate: Double) -> Double? {
        let frame = Int(0.04 * sampleRate)
        var best: (energy: Double, start: Int)?
        var start = 0
        while start + frame <= samples.count {
            let energy = samples[start..<start + frame].reduce(0.0) { $0 + Double($1 * $1) }
            if best == nil || energy > best!.energy { best = (energy, start) }
            start += frame / 2
        }
        guard let best, best.energy > 1e-4 else { return nil }
        let chunk = Array(samples[best.start..<best.start + frame])
        var bestLag = 0, bestValue = -Double.infinity
        for lag in Int(sampleRate / 400)...Int(sampleRate / 60) {
            var sum = 0.0
            for i in 0..<(chunk.count - lag) { sum += Double(chunk[i] * chunk[i + lag]) }
            if sum > bestValue { bestValue = sum; bestLag = lag }
        }
        return bestLag > 0 ? sampleRate / Double(bestLag) : nil
    }

    /// Other voices for calibration, away from `owner`.
    static func cohort(avoiding owner: Double, count: Int = 48) -> [[Float]] {
        (0..<count).map { i in
            var f0 = 60 * pow(2, Double(i % 24) / 6)
            if abs(log2(f0 / owner)) < 0.35 { f0 *= 1.6 }
            return bump(f0 * (1 + 0.01 * Double(i / 24)))
        }
    }
}

/// An utterance made of synthetic voiced words with a matching script.
struct SpokenClip {
    var samples: [Float] = []
    var words: [TranscriptWord] = []
    var speechEnd = 0.0

    init(f0: Double, words spoken: [String], lead: Double = 0.6, gapAfterFirst: Double = 0.1, tail: Double = 1.5, level: Double = 0.1) {
        samples = SyntheticSpeech.silence(lead)
        var t = lead
        for (i, word) in spoken.enumerated() {
            if i > 0 {
                let gap = i == 1 ? gapAfterFirst : 0.06
                samples += SyntheticSpeech.silence(gap, seed: UInt64(i))
                t += gap
            }
            let duration = max(0.25, Double(word.count) * 0.07)
            samples += SyntheticSpeech.voice(f0: f0, duration: duration, level: level, seed: UInt64(i + 10))
            words.append(TranscriptWord(text: word, start: t, end: t + duration))
            t += duration
        }
        speechEnd = t
        samples += SyntheticSpeech.silence(tail, seed: 99)
    }

    static func + (a: SpokenClip, b: SpokenClip) -> SpokenClip {
        var out = a
        let offset = Double(a.samples.count) / 16000
        out.samples += b.samples
        out.words += b.words.map { TranscriptWord(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
        out.speechEnd = b.speechEnd + offset
        return out
    }
}

final class StaticPresence: FacePresenceProviding {
    var present: Bool
    init(present: Bool) { self.present = present }
    func presence(at time: Double) -> FacePresence {
        present ? FacePresence(present: true, confidence: 0.9, timestamp: time - 0.03) : .absent(at: time)
    }
}

final class Executor: VoiceCommandExecutor {
    var performed: [Command] = []
    var outcome: CommandOutcome = .done
    func perform(_ command: Command) -> CommandOutcome { performed.append(command); return outcome }
}

final class FakeLLM: LLMToolCaller {
    var reply: ToolCall?
    var calls: [String] = []
    func propose(transcript: String, tools: [ToolDefinition], completion: @escaping (ToolCall?) -> Void) {
        calls.append(transcript)
        completion(reply)
    }
}

/// A pipeline with fakes around it, driven by synthetic audio and a stepped clock.
final class Harness {
    let owner = 120.0
    var now = 0.0
    let executor = Executor()
    let confirmation = ManualConfirmation()
    let speech: RecordingSpeechOutput
    let presence = StaticPresence(present: true)
    var camera = FaceCameraStatus.running
    let pointing = PointingHistory(capacity: 60)
    var events: [VoiceEvent] = []
    var pipeline: VoicePipeline!
    let wakeTranscriber = ScriptedTranscriber(partialDelay: 0.15, finalDelay: 0.1)
    let commandTranscriber = ScriptedTranscriber(partialDelay: 0.15, finalDelay: 0.1)

    init(enrolled: Bool = true, policy: PresencePolicy = PresencePolicy(), finishSpeaking: Bool = true) {
        speech = RecordingSpeechOutput(finishImmediately: finishSpeaking)
        let embedder = PitchEmbedder()
        let cohort = PitchEmbedder.cohort(avoiding: owner)
        let enrollment = (0..<6).map { PitchEmbedder.bump(owner * (1 + 0.01 * Double($0))) }
        let template = enrolled ? try! ThresholdCalibration.calibrate(modelID: embedder.modelID, enrollment: enrollment, cohort: cohort) : nil
        pipeline = VoicePipeline(wake: KeywordSpotter(transcriber: wakeTranscriber), transcriber: commandTranscriber, embedder: embedder,
                                 template: template, cohort: cohort, authorizer: CommandAuthorizer(presence: policy), presence: presence,
                                 camera: { [unowned self] in self.camera }, pointing: pointing, confirmation: confirmation,
                                 speech: speech, executor: executor, clock: { [unowned self] in self.now })
        pipeline.onEvent = { [unowned self] event, _ in self.events.append(event) }
    }

    /// Plays a clip starting at the current time, then `after` seconds of silence, calling `at` hooks on the way.
    func play(_ clip: SpokenClip, after: Double = 0, hooks: [(Double, (Harness) -> Void)] = []) {
        let origin = now
        let script = clip.words.map { TranscriptWord(text: $0.text, start: $0.start + origin, end: $0.end + origin) }
        wakeTranscriber.script = script
        commandTranscriber.script = script
        let samples = clip.samples + SyntheticSpeech.silence(after)
        var pending = hooks.sorted { $0.0 < $1.0 }
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 320)
            let start = origin + Double(index) / 16000
            now = origin + Double(end) / 16000
            pointing.record(CGPoint(x: 400, y: 300), at: now)
            pipeline.process(AudioFrame(samples: Array(samples[index..<end]), start: start))
            while let hook = pending.first, now - origin >= hook.0 { pending.removeFirst(); hook.1(self) }
            index = end
        }
    }

    func idle(_ seconds: Double) { play(SpokenClip(f0: owner, words: [], lead: 0, tail: seconds)) }

    var rejections: [VoiceRejection] { events.compactMap { if case .rejected(let r) = $0 { return r } else { return nil } } }
    var confirmationsRequested: Int { events.filter { if case .confirmationRequested = $0 { return true } else { return false } }.count }
}
