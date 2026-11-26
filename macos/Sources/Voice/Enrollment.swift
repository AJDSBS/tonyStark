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
}

public struct EnrollmentQualityPolicy: Equatable, Sendable {
    public var minimumVoiced = 1.0
    public var maximumDuration = 12.0
    public var minimumSNR = 15.0
    /// Quieter than this and the microphone is too far away or muted.
    public var minimumSpeechDB = -48.0
    public var maximumClipped = 0.001
    /// From the third phrase on, a phrase must agree with the ones before by at least this cosine;
    /// a lower score means someone else read it or the recording broke. Embedder-specific.
    public var minimumAgreement = 0.25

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

/// Ten phrases, each checked for level, noise, clipping, length and voice consistency, then
/// a calibrated template saved to the store. Audio is discarded as soon as its embedding is
/// taken, unless the user opted to keep enrollment clips (`keepAudio`), which stay in memory
/// for this session only.
public final class EnrollmentSession: EnrollmentViewModel {
    public let prompts: [String]
    public private(set) var state: EnrollmentState = .prompting(index: 0) { didSet { onChange?() } }
    public var onChange: (() -> Void)?
    public private(set) var template: SpeakerTemplate?
    public private(set) var keptAudio: [[Float]] = []
    private let embedder: SpeakerEmbedder
    private let cohort: [[Float]]
    private let store: SpeakerTemplateStore
    private let quality: EnrollmentQualityPolicy
    private let calibration: CalibrationPolicy
    private let keepAudio: Bool
    private var embeddings: [[Float]] = []
    private var candidate: [Float]?
    private var candidateAudio: [Float]?

    public init(embedder: SpeakerEmbedder, cohort: [[Float]], store: SpeakerTemplateStore,
                prompts: [String] = EnrollmentPrompts.standard, quality: EnrollmentQualityPolicy = EnrollmentQualityPolicy(),
                calibration: CalibrationPolicy = .standard, keepAudio: Bool = false) {
        self.embedder = embedder; self.cohort = cohort; self.store = store; self.prompts = prompts
        self.quality = quality; self.calibration = calibration; self.keepAudio = keepAudio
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
        return PhraseReview(quality: q, problems: problems)
    }

    public func submit(recording: [Float], sampleRate: Double) {
        guard case .prompting(let index) = state else { return }
        var review = Self.review(recording, sampleRate: sampleRate, policy: quality)
        candidate = nil; candidateAudio = nil
        if review.accepted {
            if let embedding = embedder.embed(recording, sampleRate: sampleRate) {
                if embeddings.count >= 2 {
                    let agreement = Vector.dot(Vector.normalized(Vector.mean(embeddings)), embedding)
                    if agreement < quality.minimumAgreement { review.problems.append(.differentVoice(agreement: agreement)) }
                }
                if review.accepted { candidate = embedding; candidateAudio = keepAudio ? recording : nil }
            } else {
                review.problems.append(.noEmbedding)
            }
        }
        state = .reviewing(index: index, review: review)
    }

    public func acceptPhrase() {
        guard case .reviewing(let index, let review) = state else { return }
        guard review.accepted, let embedding = candidate else { state = .prompting(index: index); return }
        embeddings.append(embedding)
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
            embeddings.removeAll()
            state = .failed("Your recordings were too noisy to tell your voice apart reliably. Try again somewhere quieter.")
        } catch CalibrationError.tooFewEmbeddings {
            state = .failed("Read at least three phrases first.")
        } catch {
            state = .failed("Enrollment could not be saved: \(error)")
        }
    }

    public func cancel() {
        embeddings.removeAll(); keptAudio.removeAll(); candidate = nil; candidateAudio = nil
        state = .failed("Enrollment cancelled.")
    }
}
