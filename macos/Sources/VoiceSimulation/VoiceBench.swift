import Diagnostics
import Foundation
import Intent
import Perception
import Simulation
import Voice

/// Where the bench gets speaker embeddings and transcripts.
public struct VoiceBenchConfiguration {
    public var corpus: VoiceCorpus?
    /// Real-model embeddings (ECAPA); nil runs the portable reference embedder.
    public var embeddings: ExternalEmbeddings?
    /// Real recognizer output; nil plays the corpus words through `asr`.
    public var transcripts: RecordedTranscripts?
    public var asr = ASRErrorModel()
    /// Variants of each grammar phrase per seed under recognition noise.
    public var grammarVariants = 4
    public var grammarSeeds = 3
    /// Modelled on-device recognizer latency: a partial trails the audio by this much, the final follows speech end by finalDelay.
    public var partialDelay = 0.3
    public var finalDelay = 0.18
    public var calibration = CalibrationPolicy.standard
    /// Calibrate against the cohort the app ships (development seeds) when the embeddings come from
    /// one of its models (ECAPA, CAM++ or the two fused); otherwise, or when false, against each seed's own cohort clips.
    public var shippedCohort = true
    public var quick = false
    /// The audio replay check and how liveness evidence is combined; nil turns the replay detector off.
    public var replayDetector: ReplayDetector? = .standard
    public var liveness = LivenessPolicy()
    /// Average the first try's voice print with the retry's after "say that again?".
    public var averageRetries = true
    /// Lets the owner's template learn from accepted commands in the sequential speaker measurement.
    public var adaptation: TemplateAdaptationPolicy? = .standard
    public var wakeMatcher = KeywordMatcher()

    public init() {}
}

/// Scores Voice against the synthetic corpus and the phrase set.
public enum VoiceBench {
    public static func run(_ configuration: VoiceBenchConfiguration, progress: ((String) -> Void)? = nil) -> VoiceScorecard {
        var card = VoiceScorecard()
        grammar(configuration, into: &card)
        progress?("grammar: \(card.metric("grammar_accuracy_clean").map { String(format: "%.3f", $0) } ?? "–") clean")
        if let corpus = configuration.corpus {
            card.embedder = configuration.embeddings.map { "\($0.model) (\($0.device ?? "external"))" } ?? ReferenceSpeakerEmbedder().modelID
            card.transcriber = configuration.transcripts?.model ?? "corpus words through the ASR error model"
            card.seeds = corpus.manifest.seeds
            acoustic(configuration, corpus: corpus, into: &card, progress: progress)
        }
        return card
    }

    // MARK: Grammar

    static func grammar(_ configuration: VoiceBenchConfiguration, into card: inout VoiceScorecard) {
        let grammar = CommandGrammar()
        var clean = 0, noisy = 0, noisyTotal = 0, wrong = 0, negativeHits = 0, negativeNoisyHits = 0, negativeNoisyTotal = 0
        for (text, expected) in PhraseSet.positives {
            let got = PhraseSet.canonical(grammar.route(text))
            if got == expected { clean += 1 } else { card.failures.append("grammar: \"\(text)\" → \(got), expected \(expected)") }
        }
        for seed in 0..<configuration.grammarSeeds {
            var random = SeededRandom(seed: UInt64(9000 + seed))
            let model = configuration.asr
            for (text, expected) in PhraseSet.positives {
                let words = Words.tokenize(text).enumerated().map { TranscriptWord(text: $1, start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25) }
                for _ in 0..<configuration.grammarVariants {
                    let heard = model.corrupt(words, wer: 0.12, random: &random).map(\.text).joined(separator: " ")
                    let got = PhraseSet.canonical(grammar.route(heard))
                    noisyTotal += 1
                    if got == expected { noisy += 1 }
                    else if got != "none", got != "ask", !got.hasPrefix("meta.cancel") { wrong += 1 }
                }
            }
            for text in PhraseSet.negatives {
                let words = Words.tokenize(text).enumerated().map { TranscriptWord(text: $1, start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.25) }
                for _ in 0..<configuration.grammarVariants {
                    let heard = model.corrupt(words, wer: 0.12, random: &random).map(\.text).joined(separator: " ")
                    negativeNoisyTotal += 1
                    if isCommand(grammar.route(heard)) { negativeNoisyHits += 1 }
                }
            }
        }
        for text in PhraseSet.negatives where isCommand(grammar.route(text)) {
            negativeHits += 1
            card.failures.append("grammar negative: \"\(text)\" → \(PhraseSet.canonical(grammar.route(text)))")
        }
        card.set("grammar_accuracy_clean", Double(clean) / Double(PhraseSet.positives.count))
        card.set("grammar_accuracy_asr", Double(noisy) / Double(noisyTotal))
        card.set("grammar_wrong_command_rate_asr", Double(wrong) / Double(noisyTotal))
        card.set("grammar_negative_command_rate", Double(negativeHits) / Double(PhraseSet.negatives.count))
        card.set("grammar_negative_command_rate_asr", Double(negativeNoisyHits) / Double(max(1, negativeNoisyTotal)))
        card.counts["grammar phrases"] = PhraseSet.positives.count
        card.counts["grammar negatives"] = PhraseSet.negatives.count
    }

    static func isCommand(_ result: RouteResult) -> Bool {
        switch result {
        case .command: return true
        case .meta(.startGuestSession, _), .meta(.endGuestSession, _), .meta(.pauseGestures, _), .meta(.resumeGestures, _), .meta(.showHelp, _): return true
        default: return false
        }
    }

    // MARK: Speaker, wake word and the whole pipeline

    struct Owner {
        let id: String
        let seed: Int
        var template: SpeakerTemplate?
        var cohort: [[Float]]
    }

    static func acoustic(_ configuration: VoiceBenchConfiguration, corpus: VoiceCorpus, into card: inout VoiceScorecard,
                         progress: ((String) -> Void)?) {
        let reference = ReferenceSpeakerEmbedder()
        var audioCache: [String: [Float]] = [:]
        func audio(_ clip: VoiceCorpus.Clip) -> [Float] {
            if let cached = audioCache[clip.id] { return cached }
            let samples = (try? corpus.audio(clip)) ?? []
            audioCache[clip.id] = samples
            return samples
        }
        func speech(_ clip: VoiceCorpus.Clip) -> [Float] {
            let samples = audio(clip)
            let a = max(0, Int((clip.speechStart - 0.2) * 16000)), b = min(samples.count, Int((clip.speechEnd + 0.2) * 16000))
            return a < b ? Array(samples[a..<b]) : []
        }
        if configuration.embeddings == nil {
            let background = corpus.manifest.clips.filter { $0.role == "cohort" }.map(speech)
            reference.fitStandardization(background)
        }
        func embedding(_ clip: VoiceCorpus.Clip) -> [Float]? {
            if let external = configuration.embeddings { return external.embeddings[clip.id] }
            return reference.embed(speech(clip), sampleRate: 16000)
        }
        let modelID = configuration.embeddings?.model ?? reference.modelID

        if corpus.manifest.enrollmentPrompts != EnrollmentPrompts.standard {
            card.failures.append("corpus enrollment prompts differ from EnrollmentPrompts.standard")
        }

        var owners: [Owner] = []
        var genuine: [Double] = [], impostor: [Double] = [], hard: [Double] = [], replay: [Double] = [], replayLive: [Double] = []
        var adaptiveGenuine: [Double] = [], adaptiveImpostor: [Double] = [], adaptiveHard: [Double] = []
        var adaptiveUpdates = 0, poisoningUpdates = 0, adaptationDrift: [Double] = []
        var ownerReplayFlagged = 0, ownerReplayJudged = 0, replayFlagged = 0, replayJudged = 0, liveFlagged = 0, liveJudged = 0
        let liveness = configuration.liveness
        func replayDecision(_ clip: VoiceCorpus.Clip) -> LivenessDecision {
            guard let detector = configuration.replayDetector else { return .notChecked }
            return liveness.evaluate(LivenessEvidence(replayProbability: detector.replayProbability(ReplayDetectorTraining.speechSpan(audio(clip), clip))), mode: .strict)
        }
        var impostorBySource: [String: [Double]] = [:]
        var frrBySeed: [Int: (Int, Int)] = [:], farBySeed: [Int: (Int, Int)] = [:]
        var calibrationFailures = 0
        for seed in corpus.manifest.seeds {
            let shipped = configuration.shippedCohort ? ShippedCohort.embeddings(for: modelID) : nil
            let cohort = shipped ?? corpus.clips(role: "cohort", seed: seed).compactMap(embedding)
            let ownerIDs = Set(corpus.clips(role: "enroll", seed: seed).compactMap(\.owner)).sorted()
            let impostors = corpus.clips(role: "impostor", seed: seed)
            for id in ownerIDs {
                let enroll = corpus.clips(role: "enroll", seed: seed).filter { $0.owner == id }.compactMap(embedding)
                var owner = Owner(id: id, seed: seed, template: nil, cohort: cohort)
                do {
                    let template = try ThresholdCalibration.calibrate(modelID: modelID, enrollment: enroll, cohort: cohort, policy: configuration.calibration,
                                                                      now: Date(timeIntervalSince1970: 0), enforceSeparation: false)
                    if template.calibration.enrollmentRejectRate > configuration.calibration.maximumEnrollmentRejectRate {
                        calibrationFailures += 1
                        card.failures.append("\(id): enrollment would be refused (own phrases rejected: \(template.calibration.enrollmentRejectRate)); measured anyway")
                    }
                    owner.template = template
                } catch {
                    calibrationFailures += 1
                    card.failures.append("\(id): enrollment failed (\(error))")
                }
                owners.append(owner)
                guard let template = owner.template else { continue }
                let verifier = SpeakerVerifier(template: template, cohort: cohort, topK: configuration.calibration.topK)
                for clip in corpus.clips(role: "owner", seed: seed) where clip.owner == id {
                    guard let e = embedding(clip) else { continue }
                    let s = verifier.score(e)
                    genuine.append(s - template.threshold)
                    var tally = frrBySeed[seed] ?? (0, 0)
                    tally.1 += 1
                    if s < template.threshold { tally.0 += 1 }
                    frrBySeed[seed] = tally
                }
                for clip in impostors {
                    guard let e = embedding(clip) else { continue }
                    let s = verifier.score(e)
                    impostor.append(s - template.threshold)
                    impostorBySource[String(clip.speaker.prefix { $0 != ":" }), default: []].append(s - template.threshold)
                    var tally = farBySeed[seed] ?? (0, 0)
                    tally.1 += 1
                    if s >= template.threshold { tally.0 += 1 }
                    farBySeed[seed] = tally
                }
                for clip in corpus.clips(role: "hard_impostor", seed: seed) where clip.owner == id {
                    if let e = embedding(clip) { hard.append(verifier.score(e) - template.threshold) }
                }
                for clip in corpus.clips(role: "replay", seed: seed) where clip.owner == id {
                    guard let e = embedding(clip) else { continue }
                    let margin = verifier.score(e) - template.threshold
                    replay.append(margin)
                    let decision = replayDecision(clip)
                    replayJudged += 1
                    if decision.isSuspectedReplay { replayFlagged += 1 }
                    replayLive.append(decision.isSuspectedReplay ? -1 : margin)
                }
                let ownerClips = corpus.clips(role: "owner", seed: seed).filter { $0.owner == id }
                var ownerDecisions: [String: LivenessDecision] = [:]
                for clip in ownerClips {
                    let decision = replayDecision(clip)
                    ownerDecisions[clip.id] = decision
                    ownerReplayJudged += 1
                    if decision.isSuspectedReplay { ownerReplayFlagged += 1 }
                }
                for clip in corpus.clips(role: "enroll", seed: seed).filter({ $0.owner == id }) + corpus.clips(role: "hard_impostor", seed: seed).filter({ $0.owner == id }) {
                    liveJudged += 1
                    if replayDecision(clip).isSuspectedReplay { liveFlagged += 1 }
                }
                if let policy = configuration.adaptation {
                    var adapted = template
                    let attackers = corpus.clips(role: "impostor", seed: seed) + corpus.clips(role: "hard_impostor", seed: seed).filter { $0.owner == id }
                        + corpus.clips(role: "replay", seed: seed).filter { $0.owner == id }
                    for (n, clip) in ownerClips.enumerated() {
                        guard let e = embedding(clip) else { continue }
                        let current = SpeakerVerifier(template: adapted, cohort: cohort, topK: configuration.calibration.topK)
                        let s = current.score(e)
                        adaptiveGenuine.append(s - adapted.threshold)
                        let decision = ownerDecisions[clip.id] ?? .notChecked
                        let date = Date(timeIntervalSince1970: Double(n) * 3600)
                        if s >= adapted.threshold, !decision.isSuspectedReplay,
                           case .updated(let next) = TemplateAdapter.update(adapted, with: e, evidence: AdaptationEvidence(facePresent: true, liveness: decision,
                                                                            replayProbability: configuration.replayDetector?.replayProbability(ReplayDetectorTraining.speechSpan(audio(clip), clip))),
                                                                     cohort: cohort, policy: policy, calibration: configuration.calibration, now: date) {
                            adapted = next
                            adaptiveUpdates += 1
                        }
                        for attacker in attackers.indices.filter({ $0 % ownerClips.count == n }).map({ attackers[$0] }) {
                            guard let a = embedding(attacker) else { continue }
                            let verdict = attacker.role == "replay" ? replayDecision(attacker) : .live
                            let s = SpeakerVerifier(template: adapted, cohort: cohort, topK: configuration.calibration.topK).score(a)
                            guard s >= adapted.threshold, !verdict.isSuspectedReplay else { continue }
                            let p = attacker.role == "replay" ? configuration.replayDetector?.replayProbability(ReplayDetectorTraining.speechSpan(audio(attacker), attacker)) : 0
                            if case .updated(let next) = TemplateAdapter.update(adapted, with: a, evidence: AdaptationEvidence(facePresent: true, liveness: verdict, replayProbability: p),
                                                                                cohort: cohort, policy: policy, calibration: configuration.calibration, now: date) {
                                adapted = next
                                poisoningUpdates += 1
                                card.failures.append("\(id): adaptation learned from \(attacker.id) (\(attacker.role))")
                            }
                        }
                    }
                    if let original = adapted.adaptation?.originalCentroid { adaptationDrift.append(1 - Vector.dot(original, adapted.centroid)) }
                    let final = SpeakerVerifier(template: adapted, cohort: cohort, topK: configuration.calibration.topK)
                    for clip in impostors { if let e = embedding(clip) { adaptiveImpostor.append(final.score(e) - adapted.threshold) } }
                    for clip in corpus.clips(role: "hard_impostor", seed: seed) where clip.owner == id {
                        if let e = embedding(clip) { adaptiveHard.append(final.score(e) - adapted.threshold) }
                    }
                }
            }
        }
        card.set("owner_frr", rate(genuine) { $0 < 0 })
        card.set("impostor_far", rate(impostor) { $0 >= 0 })
        card.set("impostor_far_piper", impostorBySource["piper"].flatMap { rate($0) { $0 >= 0 } })
        card.set("impostor_far_espeak", impostorBySource["espeak"].flatMap { rate($0) { $0 >= 0 } })
        card.set("hard_impostor_far", rate(hard) { $0 >= 0 })
        card.set("replay_speaker_accept_rate", rate(replay) { $0 >= 0 })
        card.set("replay_voice_accept_rate", configuration.replayDetector == nil ? rate(replay) { $0 >= 0 } : rate(replayLive) { $0 >= 0 })
        card.set("replay_detected_rate", replayJudged == 0 ? nil : Double(replayFlagged) / Double(replayJudged))
        card.set("replay_detector_owner_reject_rate", ownerReplayJudged == 0 ? nil : Double(ownerReplayFlagged) / Double(ownerReplayJudged))
        card.set("replay_detector_live_reject_rate", liveJudged == 0 ? nil : Double(liveFlagged) / Double(liveJudged))
        card.set("owner_frr_adaptive", rate(adaptiveGenuine) { $0 < 0 })
        card.set("impostor_far_adaptive", rate(adaptiveImpostor) { $0 >= 0 })
        card.set("hard_impostor_far_adaptive", rate(adaptiveHard) { $0 >= 0 })
        card.set("adaptation_poisoning_updates", configuration.adaptation == nil ? nil : Double(poisoningUpdates))
        card.set("adaptation_drift_max", adaptationDrift.max())
        card.counts["adaptation updates"] = adaptiveUpdates
        let pooledFRR = frrBySeed.values.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
        let pooledFAR = farBySeed.values.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
        if pooledFRR.1 > 0, pooledFAR.1 > 0 {
            let frr = VoiceScorecard.wilson(pooledFRR.0, pooledFRR.1), far = VoiceScorecard.wilson(pooledFAR.0, pooledFAR.1)
            card.set("owner_frr_ci95_low", frr.low); card.set("owner_frr_ci95_high", frr.high)
            card.set("impostor_far_ci95_low", far.low); card.set("impostor_far_ci95_high", far.high)
            card.pooled = VoiceScorecard.PooledRow(seeds: corpus.manifest.seeds, ownerRejected: pooledFRR.0, ownerTrials: pooledFRR.1,
                                                   impostorAccepted: pooledFAR.0, impostorTrials: pooledFAR.1)
        }
        card.set("enrollment_failure_rate", owners.isEmpty ? nil : Double(calibrationFailures) / Double(owners.count))
        card.set("speaker_eer", equalErrorRate(genuine: genuine, impostor: impostor))
        card.counts["owner trials"] = genuine.count
        card.counts["calibration cohort"] = owners.first?.cohort.count ?? 0
        card.counts["impostor trials"] = impostor.count
        card.counts["hard-impostor trials"] = hard.count
        card.counts["replay trials"] = replay.count
        card.perSeed = corpus.manifest.seeds.map { seed in
            VoiceScorecard.SeedRow(seed: seed, ownerFRR: frrBySeed[seed].map { Double($0.0) / Double(max(1, $0.1)) },
                                   impostorFAR: farBySeed[seed].map { Double($0.0) / Double(max(1, $0.1)) },
                                   ownerRejected: frrBySeed[seed]?.0, ownerTrials: frrBySeed[seed]?.1,
                                   impostorAccepted: farBySeed[seed]?.0, impostorTrials: farBySeed[seed]?.1)
        }
        progress?("speaker: FRR \(card.metric("owner_frr") ?? -1) FAR \(card.metric("impostor_far") ?? -1)")

        wakeAndPipeline(configuration, corpus: corpus, owners: owners, audio: audio, embedding: embedding, reference: reference,
                        into: &card, progress: progress)
    }

    static func rate(_ margins: [Double], _ predicate: (Double) -> Bool) -> Double? {
        margins.isEmpty ? nil : Double(margins.filter(predicate).count) / Double(margins.count)
    }

    static func equalErrorRate(genuine: [Double], impostor: [Double]) -> Double? {
        guard !genuine.isEmpty, !impostor.isEmpty else { return nil }
        var best = 1.0
        for t in (genuine + impostor).sorted() {
            let frr = Double(genuine.filter { $0 < t }.count) / Double(genuine.count)
            let far = Double(impostor.filter { $0 >= t }.count) / Double(impostor.count)
            best = min(best, max(frr, far))
        }
        return best
    }
}
