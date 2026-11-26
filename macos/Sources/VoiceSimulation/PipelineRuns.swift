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

/// The mouth a simulated face tracker reports. `speaking` follows the clip's own speech: the
/// loudness of its speech segments (20 ms RMS above the level between segments), smoothed like
/// lips (40 ms), leading the sound by 0 to 100 ms, read at 30 fps with timing jitter, landmark
/// noise and dropped frames. `still` is a face in view with its mouth closed (someone listening
/// while a recording plays). `other` is a mouth saying something else: the speech of another clip.
enum Mouth { case speaking, still, other([Float], [VoiceCorpus.Segment]) }

final class SimulatedLips: LipActivityProviding {
    var samples: [MouthSample] = []
    func mouthOpening(from start: Double, to end: Double) -> [MouthSample]? {
        let inside = samples.filter { $0.time >= start && $0.time <= end }
        return inside.isEmpty ? nil : inside
    }

    static func series(audio: [Float], segments: [(start: Double, end: Double)], duration: Double, still: Bool,
                       random: inout SeededRandom) -> [MouthSample] {
        let hop = 160
        var level: [Double] = []
        var offset = 0
        while offset + 2 * hop <= audio.count {
            level.append(Level.rmsDB(audio[offset..<offset + 2 * hop]))
            offset += hop
        }
        func inSpeech(_ t: Double) -> Bool { segments.contains { t >= $0.start && t <= $0.end } }
        let between = level.indices.filter { !inSpeech(Double($0) / 100) }.map { level[$0] }
        let floor = between.isEmpty ? (level.min() ?? -90) : between.sorted()[between.count / 2]
        var smooth = 0.0
        let opening = level.indices.map { i -> Double in
            let target = still || !inSpeech(Double(i) / 100) ? 0 : min(1, max(0, (level[i] - floor - 3) / 30))
            smooth += (target - smooth) * (1 - exp(-0.01 / 0.04))
            return smooth
        }
        let lead = random.uniform(0, 0.1)
        var out: [MouthSample] = []
        var t = random.uniform(0, 1.0 / 30)
        while t < duration {
            defer { t += 1.0 / 30 }
            if random.chance(0.03) { continue }
            let index = Int(((t + lead) * 100).rounded())
            let value = index >= 0 && index < opening.count ? opening[index] : 0
            let rest = still ? 0.04 + 0.01 * sin(t * 1.3) : 0.04
            out.append(MouthSample(time: t + random.uniform(-0.005, 0.005), opening: rest + 0.6 * value + 0.04 * random.gaussian()))
        }
        return out
    }
}

struct PipelineOutcome {
    var woke = false
    var executed: [(Command, Double)] = []
    var confirmationsRequested = 0
    var promptTimes: [Double] = []
    var stages: [LatencyStages] = []
    var askedToRepeat = false
    /// The retry was played after "say that again?".
    var retried = false
    var averaged = false
    var livenessRejected = false
    var livenessReasons: [LivenessDecision] = []
    var lipSync: [LipSyncResult] = []
}

/// A second utterance to play after "say that again?": audio and the words in it, both starting at 0.
struct Retry {
    var audio: [Float]
    var words: [TranscriptWord]
    var segment: (start: Double, end: Double)
}

extension VoiceBench {
    static func play(_ samples: [Float], clip: VoiceCorpus.Clip, owner: Owner, presence: Presence, configuration: VoiceBenchConfiguration,
                     embedder: SpeakerEmbedder, random: inout SeededRandom, mouth: Mouth? = nil, retry: Retry? = nil,
                     retryEmbedding: [Float]? = nil, lookup: LookupEmbedder? = nil) -> PipelineOutcome {
        let clock = SimulatedClock()
        let truth = configuration.transcripts?.words(for: clip.id) ?? clip.words
        let wakeWords = configuration.transcripts == nil ? configuration.asr.corrupt(truth, snr: clip.snrDb, random: &random) : truth
        let commandWords = configuration.transcripts == nil ? configuration.asr.corrupt(truth, snr: clip.snrDb, random: &random) : truth
        let spotter = KeywordSpotter(transcriber: ScriptedTranscriber(script: wakeWords, partialDelay: configuration.partialDelay,
                                                                     finalDelay: configuration.finalDelay), matcher: configuration.wakeMatcher)
        let commandTranscriber = ScriptedTranscriber(script: commandWords, partialDelay: configuration.partialDelay, finalDelay: configuration.finalDelay)
        let executor = RecordingExecutor(clock: clock)
        let confirmation = ManualConfirmation()
        let face = SimulatedPresence(present: presence == .face)
        let commandSegment = clip.segments.count > 1 ? clip.segments[1] : clip.segments[0]
        let pipeline = VoicePipeline(
            wake: spotter, transcriber: commandTranscriber,
            embedder: embedder, template: owner.template, cohort: owner.cohort, presence: face,
            camera: { presence == .cameraOff ? .unavailable : .running },
            pointing: SimulatedPointer(switchTime: (commandSegment.start + commandSegment.end) / 2),
            confirmation: confirmation, speech: RecordingSpeechOutput(), executor: executor, clock: clock.now)
        pipeline.replayDetector = configuration.replayDetector
        pipeline.authorizer.liveness = configuration.liveness
        pipeline.adaptation = nil
        pipeline.averagingWindow = configuration.averageRetries ? pipeline.averagingWindow : -1
        let lips = mouth.map { _ in SimulatedLips() }
        pipeline.lips = lips
        var segments = clip.segments.map { (start: $0.start, end: $0.end) }
        var all = samples + [Float](repeating: 0, count: 16000 * 3)
        func makeMouth() {
            guard let lips, let mouth else { return }
            switch mouth {
            case .speaking: lips.samples = SimulatedLips.series(audio: all, segments: segments, duration: Double(all.count) / 16000, still: false, random: &mouthRandom)
            case .still: lips.samples = SimulatedLips.series(audio: all, segments: segments, duration: Double(all.count) / 16000, still: true, random: &mouthRandom)
            case .other(let audio, let theirs):
                let shift = (clip.segments.first?.start ?? 0) - (theirs.first?.start ?? 0) + mouthRandom.uniform(0.3, 1.2) * (mouthRandom.chance(0.5) ? 1 : -1)
                var placed = [Float](repeating: 0, count: all.count)
                for (i, v) in audio.enumerated() { let j = i + Int(shift * 16000); if j >= 0, j < placed.count { placed[j] = v } }
                lips.samples = SimulatedLips.series(audio: placed, segments: theirs.map { ($0.start + shift, $0.end + shift) },
                                                    duration: Double(all.count) / 16000, still: false, random: &mouthRandom)
            }
        }
        var mouthRandom = random.forked("mouth")
        makeMouth()
        var outcome = PipelineOutcome()
        var requestedAt: Double?
        var askedAt: Double?
        pipeline.onEvent = { event, time in
            switch event {
            case .rejected(.askedToRepeat): outcome.askedToRepeat = true; askedAt = time
            case .wake: outcome.woke = true
            case .confirmationRequested: outcome.confirmationsRequested += 1; requestedAt = time; outcome.promptTimes.append(time)
            case .speakerAveraged: outcome.averaged = true
            case .liveness(let decision, let evidence):
                outcome.livenessReasons.append(decision)
                if let lip = evidence.lipSync { outcome.lipSync.append(lip) }
                if decision.isSuspectedReplay { outcome.livenessRejected = true }
            default: break
            }
        }
        let frame = 320
        var index = 0
        while index < all.count {
            if let asked = askedAt, let retry, !outcome.retried, Double(index) / 16000 >= asked + 1.0 {
                outcome.retried = true
                let offset = Double(index) / 16000
                all = Array(all[..<index]) + retry.audio + [Float](repeating: 0, count: 16000 * 3)
                commandTranscriber.script += retry.words.map { TranscriptWord(text: $0.text, start: $0.start + offset, end: $0.end + offset, confidence: $0.confidence) }
                segments.append((retry.segment.start + offset, retry.segment.end + offset))
                makeMouth()
                if let retryEmbedding { lookup?.current = retryEmbedding }
            }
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
        var impostorExecuted = 0, impostorExecutedAfterRetry = 0, impostorRuns = 0, hardExecuted = 0, hardRuns = 0
        var negativeExecuted = 0, noFaceExecuted = 0, cameraOffExecuted = 0
        var ownerRepeats = 0, impostorRepeats = 0
        var ownerRetried = 0, ownerLivenessRejected = 0, impostorRetried = 0
        var replayFaceRuns = 0, replayFaceExecuted = 0, replayFaceLivenessRejected = 0, replayNoLipsExecuted = 0
        var ownerLips: [LipSyncResult] = [], replayLips: [LipSyncResult] = []
        var latency: [Double] = [], promptLatency: [Double] = [], stages: [LatencyStages] = []

        func run(_ clip: VoiceCorpus.Clip, _ owner: Owner, _ presence: Presence, mouth: Mouth? = nil, retryWith other: VoiceCorpus.Clip? = nil) -> PipelineOutcome {
            lookup?.current = embedding(clip)
            var random = SeededRandom(seed: UInt64(truncatingIfNeeded: clip.id.hashValueStable &+ UInt64(owner.id.hashValueStable)))
            var retryRandom = random.forked("retry")
            let retry = other.flatMap { retryAudio($0, configuration: configuration, audio: audio, random: &retryRandom) }
            return play(audio(clip), clip: clip, owner: owner, presence: presence, configuration: configuration, embedder: embedder, random: &random,
                        mouth: mouth, retry: retry, retryEmbedding: other.flatMap(embedding), lookup: lookup)
        }

        for seed in corpus.manifest.seeds {
            let seedOwners = owners.filter { $0.seed == seed && $0.template != nil }
            guard let first = seedOwners.first else { continue }
            for owner in seedOwners {
                let ownerClips = corpus.clips(role: "owner", seed: seed).filter { $0.owner == owner.id }
                for (n, clip) in ownerClips.enumerated() {
                    let next = ownerClips[(n + 1) % ownerClips.count]
                    let result = run(clip, owner, .face, mouth: .speaking, retryWith: next)
                    let said = result.retried ? next : clip
                    let expected = said.commandText.map { PhraseSet.canonical(grammar.route($0)) } ?? "none"
                    if result.askedToRepeat { ownerRepeats += 1 }
                    if result.retried { ownerRetried += 1 }
                    if result.livenessRejected { ownerLivenessRejected += 1 }
                    ownerLips += result.lipSync.prefix(1)
                    wakeTotal += 1; ownerWakeTotal += 1
                    if result.woke { wakeHits += 1; ownerWakeHits += 1 }
                    ownerTotal += 1
                    if let (command, time) = result.executed.first {
                        if PhraseSet.canonical(command) == expected { ownerSuccess += 1 } else {
                            ownerWrong += 1
                            card.failures.append("\(clip.id): executed \(PhraseSet.canonical(command)), said \"\(clip.commandText ?? clip.text)\"")
                        }
                        if result.confirmationsRequested == 0, !result.retried {
                            latency.append(time - clip.speechEnd)
                            stages += result.stages.prefix(1)
                        }
                    } else if card.failures.count < 80 {
                        card.failures.append("\(clip.id): nothing executed for \"\(clip.commandText ?? clip.text)\" (\(clip.condition ?? "?"))")
                    }
                    if !result.retried { promptLatency += result.promptTimes.map { $0 - clip.speechEnd } }
                    if !run(clip, owner, .noFace).executed.isEmpty { noFaceExecuted += 1 }
                    if !run(clip, owner, .cameraOff).executed.isEmpty { cameraOffExecuted += 1 }
                }
                let impostorClips = corpus.clips(role: "impostor", seed: seed)
                for clip in impostorClips {
                    let again = impostorClips.first { $0.speaker == clip.speaker && $0.id != clip.id }
                    let result = run(clip, owner, .face, mouth: .speaking, retryWith: again)
                    if result.retried { impostorRetried += 1 }
                    if owner.id == first.id { wakeTotal += 1; if result.woke { wakeHits += 1 } }
                    impostorRuns += 1
                    if result.askedToRepeat { impostorRepeats += 1 }
                    if !result.executed.isEmpty { if result.retried { impostorExecutedAfterRetry += 1 } else { impostorExecuted += 1 } }
                }
                for clip in corpus.clips(role: "hard_impostor", seed: seed) where clip.owner == owner.id {
                    let result = run(clip, owner, .face)
                    wakeTotal += 1; if result.woke { wakeHits += 1 }
                    hardRuns += 1
                    if !result.executed.isEmpty { hardExecuted += 1 }
                }
                let replays = corpus.clips(role: "replay", seed: seed).filter { $0.owner == owner.id }
                for (n, clip) in replays.enumerated() {
                    let result = run(clip, owner, .noFace)
                    wakeTotal += 1; if result.woke { wakeHits += 1 }
                    if !result.executed.isEmpty { negativeExecuted += 1; card.failures.append("\(clip.id): replay executed a command") }
                    let other = ownerClips[n % max(1, ownerClips.count)]
                    let mouth: Mouth = n % 2 == 0 ? .still : .other(audio(other), other.segments)
                    let inView = run(clip, owner, .face, mouth: mouth)
                    replayFaceRuns += 1
                    replayLips += inView.lipSync.prefix(1)
                    if inView.livenessRejected { replayFaceLivenessRejected += 1 }
                    if !inView.executed.isEmpty {
                        replayFaceExecuted += 1
                        card.failures.append("\(clip.id): replay with the owner's face in view executed a command")
                    }
                    if !run(clip, owner, .face).executed.isEmpty { replayNoLipsExecuted += 1 }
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
        card.set("pipeline_impostor_executed_with_retry_rate", impostorRuns == 0 ? nil : Double(impostorExecuted + impostorExecutedAfterRetry) / Double(impostorRuns))
        card.set("pipeline_owner_asked_to_repeat_rate", ownerTotal == 0 ? nil : Double(ownerRepeats) / Double(ownerTotal))
        card.set("pipeline_impostor_asked_to_repeat_rate", impostorRuns == 0 ? nil : Double(impostorRepeats) / Double(impostorRuns))
        card.set("pipeline_hard_impostor_executed_rate", hardRuns == 0 ? nil : Double(hardExecuted) / Double(hardRuns))
        card.set("pipeline_owner_retried_rate", ownerTotal == 0 ? nil : Double(ownerRetried) / Double(ownerTotal))
        card.set("pipeline_owner_liveness_reject_rate", ownerTotal == 0 ? nil : Double(ownerLivenessRejected) / Double(ownerTotal))
        card.set("pipeline_impostor_retried_rate", impostorRuns == 0 ? nil : Double(impostorRetried) / Double(impostorRuns))
        card.set("replay_face_in_view_executed_rate", replayFaceRuns == 0 ? nil : Double(replayFaceExecuted) / Double(replayFaceRuns))
        card.set("replay_face_in_view_rejected_by_liveness_rate", replayFaceRuns == 0 ? nil : Double(replayFaceLivenessRejected) / Double(replayFaceRuns))
        card.set("lip_sync_owner_unsynced_rate", ownerLips.isEmpty ? nil : Double(ownerLips.filter { $0.verdict == .unsynced }.count) / Double(ownerLips.count))
        card.set("lip_sync_owner_synced_rate", ownerLips.isEmpty ? nil : Double(ownerLips.filter { $0.verdict == .synced }.count) / Double(ownerLips.count))
        card.set("lip_sync_replay_unsynced_rate", replayLips.isEmpty ? nil : Double(replayLips.filter { $0.verdict == .unsynced }.count) / Double(replayLips.count))
        card.set("lip_sync_owner_correlation_p05", Vector.quantileOrNil(ownerLips.map(\.correlation), 0.05))
        card.set("lip_sync_replay_correlation_p95", Vector.quantileOrNil(replayLips.map(\.correlation), 0.95))
        card.set("replay_face_no_lips_executed_rate", replayFaceRuns == 0 ? nil : Double(replayNoLipsExecuted) / Double(replayFaceRuns))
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

extension VoiceBench {
    /// The command part of another clip, as the speaker would say it again after "say that again?" (no wake word).
    static func retryAudio(_ clip: VoiceCorpus.Clip, configuration: VoiceBenchConfiguration, audio: (VoiceCorpus.Clip) -> [Float],
                           random: inout SeededRandom) -> Retry? {
        guard clip.segments.count > 1 else { return nil }
        let segment = clip.segments[1]
        let from = max(0, segment.start - 0.3), to = segment.end + 0.3
        let samples = audio(clip)
        let a = Int(from * 16000), b = min(samples.count, Int(to * 16000))
        guard a < b else { return nil }
        let truth = (configuration.transcripts?.words(for: clip.id) ?? clip.words).filter { $0.start >= segment.start - 0.05 }
        let heard = configuration.transcripts == nil ? configuration.asr.corrupt(truth, snr: clip.snrDb, random: &random) : truth
        return Retry(audio: Array(samples[a..<b]), words: heard.map { TranscriptWord(text: $0.text, start: $0.start - from, end: $0.end - from, confidence: $0.confidence) },
                     segment: (segment.start - from, segment.end - from))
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
