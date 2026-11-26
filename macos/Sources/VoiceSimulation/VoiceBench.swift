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
    /// its model; otherwise, or when false, against each seed's own cohort clips.
    public var shippedCohort = true
    public var quick = false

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
        case .meta(.startGuestSession, _), .meta(.endGuestSession, _): return true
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
        var genuine: [Double] = [], impostor: [Double] = [], hard: [Double] = [], replay: [Double] = []
        var impostorBySource: [String: [Double]] = [:]
        var frrBySeed: [Int: (Int, Int)] = [:], farBySeed: [Int: (Int, Int)] = [:]
        var calibrationFailures = 0
        for seed in corpus.manifest.seeds {
            let cohort = configuration.shippedCohort && modelID == ShippedCohort.model
                ? ShippedCohort.embeddings : corpus.clips(role: "cohort", seed: seed).compactMap(embedding)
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
                    if let e = embedding(clip) { replay.append(verifier.score(e) - template.threshold) }
                }
            }
        }
        card.set("owner_frr", rate(genuine) { $0 < 0 })
        card.set("impostor_far", rate(impostor) { $0 >= 0 })
        card.set("impostor_far_piper", impostorBySource["piper"].flatMap { rate($0) { $0 >= 0 } })
        card.set("impostor_far_espeak", impostorBySource["espeak"].flatMap { rate($0) { $0 >= 0 } })
        card.set("hard_impostor_far", rate(hard) { $0 >= 0 })
        card.set("replay_voice_accept_rate", rate(replay) { $0 >= 0 })
        card.set("enrollment_failure_rate", owners.isEmpty ? nil : Double(calibrationFailures) / Double(owners.count))
        card.set("speaker_eer", equalErrorRate(genuine: genuine, impostor: impostor))
        card.counts["owner trials"] = genuine.count
        card.counts["calibration cohort"] = owners.first?.cohort.count ?? 0
        card.counts["impostor trials"] = impostor.count
        card.counts["hard-impostor trials"] = hard.count
        card.counts["replay trials"] = replay.count
        card.perSeed = corpus.manifest.seeds.map { seed in
            VoiceScorecard.SeedRow(seed: seed, ownerFRR: frrBySeed[seed].map { Double($0.0) / Double(max(1, $0.1)) },
                                   impostorFAR: farBySeed[seed].map { Double($0.0) / Double(max(1, $0.1)) })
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
