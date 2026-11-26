import Foundation
import Intent
import Perception
@testable import Voice
import VoiceSimulation

/// A voice pipeline with the pieces that need a microphone and models replaced: synthetic speech with its transcript scripted,
/// a pitch-based speaker embedder, a face that is always present, and a recording executor. The confirmation source is the
/// one the app gives to the real controller, so the answer comes from the hand.
final class VoiceRig {
    let owner = 120.0
    var now: Double
    let executor = VoiceExecutor()
    let confirmation: ManualConfirmation
    let speech = RecordingSpeechOutput(finishImmediately: true)
    let pointing = PointingHistory(capacity: 60)
    var events: [VoiceEvent] = []
    var pipeline: VoicePipeline!
    let wakeTranscriber = ScriptedTranscriber(partialDelay: 0.15, finalDelay: 0.1)
    let commandTranscriber = ScriptedTranscriber(partialDelay: 0.15, finalDelay: 0.1)

    init(confirmation: ManualConfirmation, start: Double) {
        self.confirmation = confirmation
        now = start
        let embedder = RigEmbedder()
        let cohort = RigEmbedder.cohort(avoiding: owner)
        let enrollment = (0..<6).map { RigEmbedder.bump(owner * (1 + 0.01 * Double($0))) }
        let template = try! ThresholdCalibration.calibrate(modelID: embedder.modelID, enrollment: enrollment, cohort: cohort)
        pipeline = VoicePipeline(wake: KeywordSpotter(transcriber: wakeTranscriber), transcriber: commandTranscriber, embedder: embedder,
                                 template: template, cohort: cohort, authorizer: CommandAuthorizer(), presence: RigPresence(),
                                 camera: { .running }, pointing: pointing, confirmation: confirmation, speech: speech, executor: executor,
                                 clock: { [unowned self] in self.now })
        pipeline.onEvent = { [unowned self] event, _ in self.events.append(event) }
    }

    /// Speaks `words` as the owner, then stays silent for `after` seconds.
    func say(_ words: String, after: Double) {
        let origin = now
        let clip = RigClip(f0: owner, words: words.split(separator: " ").map(String.init))
        let script = clip.words.map { TranscriptWord(text: $0.text, start: $0.start + origin, end: $0.end + origin) }
        wakeTranscriber.script = script
        commandTranscriber.script = script
        let samples = clip.samples + SyntheticSpeech.silence(after)
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 320)
            now = origin + Double(end) / 16000
            pointing.record(CGPoint(x: 400, y: 300), at: now)
            pipeline.process(AudioFrame(samples: Array(samples[index..<end]), start: origin + Double(index) / 16000))
            index = end
        }
    }

    func idle(_ seconds: Double) {
        let origin = now
        let samples = SyntheticSpeech.silence(seconds)
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + 320)
            now = origin + Double(end) / 16000
            pipeline.process(AudioFrame(samples: Array(samples[index..<end]), start: origin + Double(index) / 16000))
            index = end
        }
    }

    var rejections: [VoiceRejection] { events.compactMap { if case .rejected(let r) = $0 { return r } else { return nil } } }
}

final class VoiceExecutor: VoiceCommandExecutor {
    var performed: [Command] = []
    func perform(_ command: Command) -> CommandOutcome { performed.append(command); return .done }
}

final class RigPresence: FacePresenceProviding {
    func presence(at time: Double) -> FacePresence { FacePresence(present: true, confidence: 0.9, timestamp: time - 0.03) }
}

/// A toy speaker embedder: a bump at the voice's pitch on a log-frequency axis, so voices at different pitches are different speakers.
final class RigEmbedder: SpeakerEmbedder {
    let modelID = "test-pitch"
    let dimension = 24

    func embed(_ samples: [Float], sampleRate: Double) -> [Float]? {
        guard let f0 = Self.pitch(samples, sampleRate: sampleRate) else { return nil }
        return Self.bump(f0)
    }

    static func bump(_ f0: Double) -> [Float] {
        let position = log2(f0 / 60) * 6
        return Vector.normalized((0..<24).map { Float(exp(-pow(Double($0) - position, 2) / 0.8)) + 0.01 })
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

    static func cohort(avoiding owner: Double, count: Int = 48) -> [[Float]] {
        (0..<count).map { i in
            var f0 = 60 * pow(2, Double(i % 24) / 6)
            if abs(log2(f0 / owner)) < 0.35 { f0 *= 1.6 }
            return bump(f0 * (1 + 0.01 * Double(i / 24)))
        }
    }
}

/// Synthetic voiced words with a matching script.
struct RigClip {
    var samples: [Float] = []
    var words: [TranscriptWord] = []

    init(f0: Double, words spoken: [String], lead: Double = 0.6, tail: Double = 1.5) {
        samples = SyntheticSpeech.silence(lead)
        var t = lead
        for (i, word) in spoken.enumerated() {
            if i > 0 {
                let gap = i == 1 ? 0.1 : 0.06
                samples += SyntheticSpeech.silence(gap, seed: UInt64(i))
                t += gap
            }
            let duration = max(0.25, Double(word.count) * 0.07)
            samples += SyntheticSpeech.voice(f0: f0, duration: duration, level: 0.1, seed: UInt64(i + 10))
            words.append(TranscriptWord(text: word, start: t, end: t + duration))
            t += duration
        }
        samples += SyntheticSpeech.silence(tail, seed: 99)
    }
}
