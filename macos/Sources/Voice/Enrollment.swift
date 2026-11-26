import Foundation

/// The phrases the owner reads once. The first ten cover English vowels, fricatives, nasals and
/// stops, three with the wake word. The last six are short, like the commands themselves (the
/// wake word alone, five brief requests, a reply), so the voice print has heard the owner speak
/// the way they will speak to it; on the synthetic development seeds this cut ECAPA's owner rejections
/// at a 1% impostor rate from 28% to 20%. None of them is a phrase from the bench's command list.
/// Keep in step with ENROLLMENT + ENROLLMENT_SHORT in scripts/voice/generate-corpus.py; the bench checks.
public enum EnrollmentPrompts {
    public static let standard = [
        "Jarvis, show me the weather for this weekend.",
        "The quick brown fox jumps over the lazy dog.",
        "Please call Stella and ask her to bring these things from the store.",
        "Six thick thistle sticks sat beside the zoo gate.",
        "Jarvis, open my calendar and move the meeting to Thursday.",
        "Bright vixens jump while dozy fowl quack.",
        "A shy cowboy measured the huge orange pumpkin.",
        "Jarvis, turn the music down and pause the video.",
        "We watched yellow ships pull away from the harbor at noon.",
        "Judge Rachel put the beige treasure in a wooden box.",
        "Jarvis.",
        "Jarvis, lock the screen.",
        "Hey Jarvis, show me my downloads folder.",
        "Jarvis, zoom in on that photo.",
        "Okay, Jarvis, go back.",
        "Yes, that's right."
    ]

    /// Stand-ins offered after a phrase has failed `EnrollmentQualityPolicy.maximumAttempts` times,
    /// the first set for the ten read sentences and the second for the six short phrases.
    public static let alternates = [
        "My favourite place to read is a quiet room with a big window.",
        "Five or six big jet planes zoomed quickly by the tower.",
        "Please remember to bring your umbrella and a warm jacket."
    ]
    public static let shortAlternates = [
        "Jarvis, open my notes.",
        "Hey Jarvis, what time is it?",
        "No, thank you."
    ]

    /// The six short command-like phrases and their stand-ins, which are checked against
    /// `EnrollmentQualityPolicy.minimumVoicedShort` and not for how much of the recording is speech.
    public static func isShort(_ prompt: String) -> Bool {
        standard.suffix(6).contains(prompt) || shortAlternates.contains(prompt)
    }
}

public struct EnrollmentQualityPolicy: Equatable, Sendable {
    public var minimumVoiced = 1.0
    /// `minimumVoiced` for the short phrases (`EnrollmentPrompts.isShort`): "Jarvis." alone is about half a second.
    public var minimumVoicedShort = 0.3
    public var maximumDuration = 12.0
    public var minimumSNR = 15.0
    /// Quieter than this and the microphone is too far away or muted.
    public var minimumSpeechDB = -48.0
    public var maximumClipped = 0.001
    /// From the third phrase on, a phrase must agree with the ones before by at least this cosine;
    /// a lower score means someone else read it or the recording broke. Embedder-specific.
    public var minimumAgreement = 0.25
    /// From the fourth phrase on, a phrase whose agreement with the others is this many standard
    /// deviations below the agreements the accepted phrases had is read again: it is probably
    /// another voice, a cough, or a much louder or quieter delivery than the rest.
    public var maximumAgreementDrop = 4.0
    /// Voiced time over the recording's length. Below it the recording is mostly silence or the
    /// phrase was read far from the microphone.
    public var minimumSpeechRatio = 0.25
    /// Recordings the replay detector scores at or above this are refused (enrollment from a recording).
    public var maximumReplayProbability = 0.93
    /// After this many refused recordings of one phrase, it is swapped for a stand-in.
    public var maximumAttempts = 3

    public init() {}
}

public enum PhraseProblem: Equatable, Sendable {
    case noSpeech
    case tooShort
    case tooLong
    case tooQuiet
    case tooNoisy(snr: Double)
    case clipped
    case differentVoice(agreement: Double)
    case noEmbedding
    case mostlySilence(speechRatio: Double)
    case soundsReplayed(probability: Double)
    case unlikeTheOthers(agreement: Double)
}

public struct PhraseReview: Equatable, Sendable {
    public var quality: SignalQuality
    public var problems: [PhraseProblem]
    public var accepted: Bool { problems.isEmpty }

    /// What to tell the user, in one sentence.
    public var advice: String {
        guard let first = problems.first else { return "Got it." }
        switch first {
        case .noSpeech: return "I didn't hear anything. Check that the right microphone is selected."
        case .tooShort: return "That was too short. Read the whole phrase."
        case .tooLong: return "That ran long. Start right after the prompt and stop when the phrase ends."
        case .tooQuiet: return "That was very quiet. Move closer to the microphone."
        case .tooNoisy: return "It's too noisy here. Find a quieter spot or turn off the noise, then try again."
        case .clipped: return "That was too loud and distorted. Move back a little from the microphone."
        case .differentVoice: return "That didn't sound like the earlier phrases. Make sure only you are reading."
        case .noEmbedding: return "I couldn't learn your voice from that. Please read it again."
        case .mostlySilence: return "I mostly heard silence. Start reading as soon as the phrase appears, close to the microphone."
        case .soundsReplayed: return "That sounded like a recording or a speaker. Read it yourself, directly to the Mac."
        case .unlikeTheOthers: return "That sounded different from your other phrases. Read it in your usual voice, at the same distance."
        }
    }
}

public enum EnrollmentState: Equatable, Sendable {
    /// Waiting for the phrase at `index` to be read.
    case prompting(index: Int)
    /// A recording was checked; the user accepts it or reads it again.
    case reviewing(index: Int, review: PhraseReview)
    case finished
    case failed(String)
}

/// What a setup screen needs to host enrollment. Phase 2's onboarding UI drives it; the flow
/// and every rule live here, so they are tested without a screen.
public protocol EnrollmentViewModel: AnyObject {
    var state: EnrollmentState { get }
    var currentPrompt: String? { get }
    var acceptedCount: Int { get }
    var phraseCount: Int { get }
    var onChange: (() -> Void)? { get set }
    func submit(recording: [Float], sampleRate: Double)
    func acceptPhrase()
    func redoPhrase()
    func finish()
    func cancel()
}

/// Sixteen phrases, each checked for level, noise, clipping, length, how much of it is speech,
/// whether it sounds replayed (with a replay detector) and how well it agrees with the phrases
/// before it, then a calibrated template saved to the store. Audio is discarded as soon as its embedding is
/// taken, unless the user opted to keep enrollment clips (`keepAudio`), which stay in memory
/// for this session only.
public final class EnrollmentSession: EnrollmentViewModel {
    /// The phrases in order; one is swapped for a stand-in after `EnrollmentQualityPolicy.maximumAttempts` refusals.
    public private(set) var prompts: [String]
    public private(set) var state: EnrollmentState = .prompting(index: 0) { didSet { onChange?() } }
    public var onChange: (() -> Void)?
    public private(set) var template: SpeakerTemplate?
    public private(set) var keptAudio: [[Float]] = []
    /// When true, a refused recording goes straight back to `.prompting` for the same phrase, with
    /// `lastReview` holding why, instead of waiting in `.reviewing` for Read it again.
    public var autoReprompt = false
    /// The latest refused recording's review, kept until a recording of that phrase is accepted.
    public private(set) var lastReview: PhraseReview?
    /// Refused recordings per phrase index.
    public private(set) var attempts: [Int: Int] = [:]
    private let replayDetector: ReplayDetector?
    private var agreements: [Double] = []
    private let embedder: SpeakerEmbedder
    private let cohort: [[Float]]
    private let store: SpeakerTemplateStore
    private let quality: EnrollmentQualityPolicy
    private let calibration: CalibrationPolicy
    private let keepAudio: Bool
    private var embeddings: [[Float]] = []
    private var candidate: [Float]?
    private var candidateAudio: [Float]?
    private var candidateAgreement: Double?

    public init(embedder: SpeakerEmbedder, cohort: [[Float]], store: SpeakerTemplateStore,
                prompts: [String] = EnrollmentPrompts.standard, quality: EnrollmentQualityPolicy = EnrollmentQualityPolicy(),
                calibration: CalibrationPolicy = .standard, keepAudio: Bool = false, replayDetector: ReplayDetector? = nil) {
        self.embedder = embedder; self.cohort = cohort; self.store = store; self.prompts = prompts
        self.quality = quality; self.calibration = calibration; self.keepAudio = keepAudio; self.replayDetector = replayDetector
    }

    public var phraseCount: Int { prompts.count }
    public var acceptedCount: Int { embeddings.count }

    public var currentPrompt: String? {
        switch state {
        case .prompting(let index), .reviewing(let index, _): return prompts[index]
        case .finished, .failed: return nil
        }
    }

    public static func review(_ samples: [Float], sampleRate: Double, policy: EnrollmentQualityPolicy) -> PhraseReview {
        let q = SignalQuality.analyze(samples, sampleRate: sampleRate)
        var problems: [PhraseProblem] = []
        if q.voicedDuration < 0.2 { problems.append(.noSpeech) }
        else if q.voicedDuration < policy.minimumVoiced { problems.append(.tooShort) }
        if q.duration > policy.maximumDuration { problems.append(.tooLong) }
        if q.clippedFraction > policy.maximumClipped { problems.append(.clipped) }
        if q.speechDB < policy.minimumSpeechDB, !problems.contains(.noSpeech) { problems.append(.tooQuiet) }
        if q.snrDB < policy.minimumSNR, !problems.contains(.noSpeech) { problems.append(.tooNoisy(snr: q.snrDB)) }
        let ratio = q.voicedDuration / max(q.duration, 1e-9)
        if !problems.contains(.noSpeech), ratio < policy.minimumSpeechRatio { problems.append(.mostlySilence(speechRatio: ratio)) }
        return PhraseReview(quality: q, problems: problems)
    }

    /// `review(_:sampleRate:policy:)` plus the replay detector, when one is given.
    public static func review(_ samples: [Float], sampleRate: Double, policy: EnrollmentQualityPolicy, replayDetector: ReplayDetector?) -> PhraseReview {
        var review = review(samples, sampleRate: sampleRate, policy: policy)
        if review.accepted, let p = replayDetector?.replayProbability(samples, sampleRate: sampleRate), p >= policy.maximumReplayProbability {
            review.problems.append(.soundsReplayed(probability: p))
        }
        return review
    }

    public func submit(recording: [Float], sampleRate: Double) {
        guard case .prompting(let index) = state else { return }
        var policy = quality
        if EnrollmentPrompts.isShort(prompts[index]) { policy.minimumVoiced = quality.minimumVoicedShort; policy.minimumSpeechRatio = 0 }
        var review = Self.review(recording, sampleRate: sampleRate, policy: policy, replayDetector: replayDetector)
        candidate = nil; candidateAudio = nil
        if review.accepted {
            if let embedding = embedder.embed(recording, sampleRate: sampleRate) {
                if embeddings.count >= 2 {
                    let agreement = Vector.dot(Vector.normalized(Vector.mean(embeddings)), embedding)
                    if agreement < quality.minimumAgreement { review.problems.append(.differentVoice(agreement: agreement)) }
                    else if agreements.count >= 2 {
                        let usual = Vector.meanAndDeviation(agreements)
                        if agreement < usual.mean - quality.maximumAgreementDrop * max(usual.deviation, 0.02) {
                            review.problems.append(.unlikeTheOthers(agreement: agreement))
                        }
                    }
                    if review.accepted { candidateAgreement = agreement }
                }
                if review.accepted { candidate = embedding; candidateAudio = keepAudio ? recording : nil }
            } else {
                review.problems.append(.noEmbedding)
            }
        }
        guard !review.accepted else { state = .reviewing(index: index, review: review); return }
        lastReview = review
        attempts[index, default: 0] += 1
        if attempts[index, default: 0] >= quality.maximumAttempts, let stand = standIn(for: index) {
            prompts[index] = stand
            attempts[index] = 0
        }
        state = autoReprompt ? .prompting(index: index) : .reviewing(index: index, review: review)
    }

    /// A stand-in of the same kind (read sentence or short phrase) that this session has not used yet.
    private func standIn(for index: Int) -> String? {
        let pool = EnrollmentPrompts.isShort(prompts[index]) ? EnrollmentPrompts.shortAlternates : EnrollmentPrompts.alternates
        return pool.first { !prompts.contains($0) }
    }

    public func acceptPhrase() {
        guard case .reviewing(let index, let review) = state else { return }
        guard review.accepted, let embedding = candidate else { state = .prompting(index: index); return }
        embeddings.append(embedding)
        if let agreement = candidateAgreement { agreements.append(agreement) }
        candidateAgreement = nil
        lastReview = nil
        if let audio = candidateAudio { keptAudio.append(audio) }
        candidate = nil; candidateAudio = nil
        if index + 1 < prompts.count { state = .prompting(index: index + 1) } else { finish() }
    }

    public func redoPhrase() {
        guard case .reviewing(let index, _) = state else { return }
        candidate = nil; candidateAudio = nil
        state = .prompting(index: index)
    }

    public func finish() {
        do {
            let made = try ThresholdCalibration.calibrate(modelID: embedder.modelID, enrollment: embeddings, cohort: cohort, policy: calibration)
            try store.save(made)
            template = made
            state = .finished
        } catch CalibrationError.poorSeparation {
            embeddings.removeAll(); agreements.removeAll()
            state = .failed("Your recordings were too noisy to tell your voice apart reliably. Try again somewhere quieter.")
        } catch CalibrationError.tooFewEmbeddings {
            state = .failed("Read at least three phrases first.")
        } catch {
            state = .failed("Enrollment could not be saved: \(error)")
        }
    }

    public func cancel() {
        embeddings.removeAll(); keptAudio.removeAll(); agreements.removeAll(); candidate = nil; candidateAudio = nil
        state = .failed("Enrollment cancelled.")
    }
}
