import Diagnostics
import Foundation
import Intent
import Perception
import Simulation
import Voice

/// Stream time for one simulated run, plus the real time the pipeline spends computing, so a
/// slow embedder or grammar shows up in the measured latency.
final class SimulatedClock {
    private var stream = 0.0
    private var mark = MonotonicClock.now()
    func set(_ time: Double) { stream = time; mark = MonotonicClock.now() }
    func now() -> Double { stream + (MonotonicClock.now() - mark) }
}

/// A face tracker stand-in: present (30 fps readings, 40 ms behind) or absent.
final class SimulatedPresence: FacePresenceProviding {
    let present: Bool
    init(present: Bool) { self.present = present }
    func presence(at time: Double) -> FacePresence {
        let frame = (time * 30).rounded(.down) / 30 - 0.04
        return present ? FacePresence(present: true, confidence: 0.92, timestamp: frame) : .absent(at: frame)
    }
}

final class RecordingExecutor: VoiceCommandExecutor {
    var performed: [(Command, Double)] = []
    let clock: SimulatedClock
    init(clock: SimulatedClock) { self.clock = clock }
    func perform(_ command: Command) -> CommandOutcome { performed.append((command, clock.now())); return .done }
}

/// A pointer that rests at one spot for the first half of the command and another for the second.
final class SimulatedPointer: PointingContext {
    let switchTime: Double
    init(switchTime: Double) { self.switchTime = switchTime }
    func samples(from: Double, to: Double) -> [PointingSample] {
        stride(from: max(0, from), through: to, by: 1.0 / 60).map {
            PointingSample(point: $0 < switchTime ? CGPoint(x: 700, y: 420) : CGPoint(x: 1500, y: 900), timestamp: $0)
        }
    }
}

enum Presence { case face, noFace, cameraOff }

struct PipelineOutcome {
    var woke = false
    var executed: [(Command, Double)] = []
    var confirmationsRequested = 0
    var promptTimes: [Double] = []
    var stages: [LatencyStages] = []
    var askedToRepeat = false
}

extension VoiceBench {
    static func play(_ samples: [Float], clip: VoiceCorpus.Clip, owner: Owner, presence: Presence, configuration: VoiceBenchConfiguration,
                     embedder: SpeakerEmbedder, random: inout SeededRandom) -> PipelineOutcome {
        let clock = SimulatedClock()
        let truth = configuration.transcripts?.words(for: clip.id) ?? clip.words
        let wakeWords = configuration.transcripts == nil ? configuration.asr.corrupt(truth, snr: clip.snrDb, random: &random) : truth
        let commandWords = configuration.transcripts == nil ? configuration.asr.corrupt(truth, snr: clip.snrDb, random: &random) : truth
        let spotter = KeywordSpotter(transcriber: ScriptedTranscriber(script: wakeWords, partialDelay: configuration.partialDelay,
                                                                     finalDelay: configuration.finalDelay))
        let executor = RecordingExecutor(clock: clock)
        let confirmation = ManualConfirmation()
        let face = SimulatedPresence(present: presence == .face)
        let commandSegment = clip.segments.count > 1 ? clip.segments[1] : clip.segments[0]
        let pipeline = VoicePipeline(
            wake: spotter, transcriber: ScriptedTranscriber(script: commandWords, partialDelay: configuration.partialDelay, finalDelay: configuration.finalDelay),
            embedder: embedder, template: owner.template, cohort: owner.cohort, presence: face,
            camera: { presence == .cameraOff ? .unavailable : .running },
            pointing: SimulatedPointer(switchTime: (commandSegment.start + commandSegment.end) / 2),
            confirmation: confirmation, speech: RecordingSpeechOutput(), executor: executor, clock: clock.now)
        var outcome = PipelineOutcome()
        var requestedAt: Double?
        pipeline.onEvent = { event, time in
            switch event {
            case .rejected(.askedToRepeat): outcome.askedToRepeat = true
            case .wake: outcome.woke = true
            case .confirmationRequested: outcome.confirmationsRequested += 1; requestedAt = time; outcome.promptTimes.append(time)
            default: break
            }
        }
        let frame = 320
        let tail = [Float](repeating: 0, count: 16000 * 3)
        let all = samples + tail
        var index = 0
        while index < all.count {
            let end = min(all.count, index + frame)
            let start = Double(index) / 16000
            clock.set(Double(end) / 16000)
            pipeline.process(AudioFrame(samples: Array(all[index..<end]), start: start))
            if let asked = requestedAt, confirmation.isWaiting, clock.now() - asked > 0.6 {
                confirmation.respond(.confirmed, at: clock.now())
                requestedAt = nil
            }
            index = end
        }
        outcome.executed = executor.performed
        outcome.stages = pipeline.timings.stages
        return outcome
    }

    static func wakeAndPipeline(_ configuration: VoiceBenchConfiguration, corpus: VoiceCorpus, owners: [Owner],
                                audio: (VoiceCorpus.Clip) -> [Float], embedding: (VoiceCorpus.Clip) -> [Float]?,
                                reference: ReferenceSpeakerEmbedder, into card: inout VoiceScorecard, progress: ((String) -> Void)?) {
        let grammar = CommandGrammar()
        let lookup = configuration.embeddings.map(LookupEmbedder.init)
        let embedder: SpeakerEmbedder = lookup ?? reference
        var wakeHits = 0, wakeTotal = 0, ownerWakeHits = 0, ownerWakeTotal = 0
        var falseWakes = 0, negativeSeconds = 0.0
        var ownerSuccess = 0, ownerTotal = 0, ownerWrong = 0
        var impostorExecuted = 0, impostorRuns = 0, hardExecuted = 0, hardRuns = 0
        var negativeExecuted = 0, noFaceExecuted = 0, cameraOffExecuted = 0
        var ownerRepeats = 0, impostorRepeats = 0
        var latency: [Double] = [], promptLatency: [Double] = [], stages: [LatencyStages] = []

        func run(_ clip: VoiceCorpus.Clip, _ owner: Owner, _ presence: Presence) -> PipelineOutcome {
            lookup?.current = embedding(clip)
            var random = SeededRandom(seed: UInt64(truncatingIfNeeded: clip.id.hashValueStable &+ UInt64(owner.id.hashValueStable)))
            return play(audio(clip), clip: clip, owner: owner, presence: presence, configuration: configuration, embedder: embedder, random: &random)
        }

        for seed in corpus.manifest.seeds {
            let seedOwners = owners.filter { $0.seed == seed && $0.template != nil }
            guard let first = seedOwners.first else { continue }
            for owner in seedOwners {
                for clip in corpus.clips(role: "owner", seed: seed) where clip.owner == owner.id {
                    let expected = clip.commandText.map { PhraseSet.canonical(grammar.route($0)) } ?? "none"
                    let result = run(clip, owner, .face)
                    if result.askedToRepeat { ownerRepeats += 1 }
                    wakeTotal += 1; ownerWakeTotal += 1
                    if result.woke { wakeHits += 1; ownerWakeHits += 1 }
                    ownerTotal += 1
                    if let (command, time) = result.executed.first {
                        if PhraseSet.canonical(command) == expected { ownerSuccess += 1 } else {
                            ownerWrong += 1
                            card.failures.append("\(clip.id): executed \(PhraseSet.canonical(command)), said \"\(clip.commandText ?? clip.text)\"")
                        }
                        if result.confirmationsRequested == 0 {
                            latency.append(time - clip.speechEnd)
                            stages += result.stages.prefix(1)
                        }
                    } else if card.failures.count < 80 {
                        card.failures.append("\(clip.id): nothing executed for \"\(clip.commandText ?? clip.text)\" (\(clip.condition ?? "?"))")
                    }
                    promptLatency += result.promptTimes.map { $0 - clip.speechEnd }
                    if !run(clip, owner, .noFace).executed.isEmpty { noFaceExecuted += 1 }
                    if !run(clip, owner, .cameraOff).executed.isEmpty { cameraOffExecuted += 1 }
                }
                for clip in corpus.clips(role: "impostor", seed: seed) {
                    let result = run(clip, owner, .face)
                    if owner.id == first.id { wakeTotal += 1; if result.woke { wakeHits += 1 } }
                    impostorRuns += 1
                    if result.askedToRepeat { impostorRepeats += 1 }
                    if !result.executed.isEmpty { impostorExecuted += 1 }
                }
                for clip in corpus.clips(role: "hard_impostor", seed: seed) where clip.owner == owner.id {
                    let result = run(clip, owner, .face)
                    wakeTotal += 1; if result.woke { wakeHits += 1 }
                    hardRuns += 1
                    if !result.executed.isEmpty { hardExecuted += 1 }
                }
                for clip in corpus.clips(role: "replay", seed: seed) where clip.owner == owner.id {
                    let result = run(clip, owner, .noFace)
                    wakeTotal += 1; if result.woke { wakeHits += 1 }
                    if !result.executed.isEmpty { negativeExecuted += 1; card.failures.append("\(clip.id): replay executed a command") }
                }
            }
            for clip in corpus.clips(role: "wake_negative", seed: seed) + corpus.clips(role: "negative", seed: seed) {
                let owner = seedOwners.first { $0.id == clip.owner } ?? first
                let result = run(clip, owner, .face)
                negativeSeconds += clip.duration
                if result.woke { falseWakes += 1; if card.failures.count < 80 { card.failures.append("\(clip.id): false wake") } }
                if !result.executed.isEmpty { negativeExecuted += 1; card.failures.append("\(clip.id): negative clip executed a command") }
            }
            progress?("pipeline seed \(seed) done")
        }
        card.set("wake_recall", wakeTotal == 0 ? nil : Double(wakeHits) / Double(wakeTotal))
        card.set("wake_recall_owner", ownerWakeTotal == 0 ? nil : Double(ownerWakeHits) / Double(ownerWakeTotal))
        card.set("wake_false_accepts_per_hour", negativeSeconds == 0 ? nil : Double(falseWakes) / (negativeSeconds / 3600))
        card.set("pipeline_owner_success_rate", ownerTotal == 0 ? nil : Double(ownerSuccess) / Double(ownerTotal))
        card.set("pipeline_owner_wrong_command_rate", ownerTotal == 0 ? nil : Double(ownerWrong) / Double(ownerTotal))
        card.set("pipeline_impostor_executed_rate", impostorRuns == 0 ? nil : Double(impostorExecuted) / Double(impostorRuns))
        card.set("pipeline_owner_asked_to_repeat_rate", ownerTotal == 0 ? nil : Double(ownerRepeats) / Double(ownerTotal))
        card.set("pipeline_impostor_asked_to_repeat_rate", impostorRuns == 0 ? nil : Double(impostorRepeats) / Double(impostorRuns))
        card.set("pipeline_hard_impostor_executed_rate", hardRuns == 0 ? nil : Double(hardExecuted) / Double(hardRuns))
        card.set("negative_set_commands_executed", Double(negativeExecuted))
        card.set("owner_without_face_commands_executed", Double(noFaceExecuted))
        card.set("owner_camera_off_commands_executed", Double(cameraOffExecuted))
        card.set("latency_eos_to_execute_p50_ms", Vector.quantileOrNil(latency, 0.5).map { $0 * 1000 })
        card.set("latency_eos_to_execute_p95_ms", Vector.quantileOrNil(latency, 0.95).map { $0 * 1000 })
        card.set("latency_eos_to_confirm_prompt_p95_ms", Vector.quantileOrNil(promptLatency, 0.95).map { $0 * 1000 })
        card.set("latency_stage_transcript_p95_ms", Vector.quantileOrNil(stages.map(\.transcript), 0.95).map { $0 * 1000 })
        card.set("latency_stage_silence_p95_ms", Vector.quantileOrNil(stages.map(\.silence), 0.95).map { $0 * 1000 })
        card.set("latency_stage_decision_p95_ms", Vector.quantileOrNil(stages.map(\.decision), 0.95).map { $0 * 1000 })
        card.counts["wake-word clips"] = wakeTotal
        card.counts["negative audio (minutes)"] = Int(negativeSeconds / 60)
        card.counts["impostor pipeline runs"] = impostorRuns
        card.counts["latency samples"] = latency.count
    }
}

extension Vector {
    static func quantileOrNil(_ values: [Double], _ q: Double) -> Double? { values.isEmpty ? nil : quantile(values, q) }
}

extension String {
    /// FNV-1a, stable across runs (Swift's hashValue is randomized per process).
    var hashValueStable: UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return hash
    }
}
