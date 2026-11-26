#if os(macOS)
import Diagnostics
import Foundation
import Voice
import WhisperKit

/// One Whisper model shared by the wake-word spotter and the command transcriber. Decodes run
/// one at a time on the Neural Engine; a final decode goes ahead of waiting partials, and every
/// callback arrives on the main queue. Until the model has loaded, decodes return no words.
public final class WhisperEngine {
    public private(set) var isLoaded = false
    public private(set) var loadError: String?
    public var onLoad: ((Bool) -> Void)?
    private var kit: WhisperKit?
    private var busy = false
    private var jobs: [(samples: [Float], done: ([WordTiming]) -> Void)] = []

    public init() {}

    /// `folder` holds the model files listed in the WhisperKit manifest, already verified.
    public func load(model: String, folder: URL) {
        let config = WhisperKitConfig(model: model, modelFolder: folder.path, computeOptions: ModelComputeOptions(),
                                      verbose: false, logLevel: .error, prewarm: true, load: true, download: false)
        Task {
            do {
                let kit = try await WhisperKit(config)
                DispatchQueue.main.async { self.kit = kit; self.isLoaded = true; self.onLoad?(true); self.pump() }
            } catch {
                DispatchQueue.main.async { self.loadError = "\(error)"; self.onLoad?(false) }
            }
        }
    }

    func decode(_ samples: [Float], urgent: Bool, done: @escaping ([WordTiming]) -> Void) {
        guard kit != nil || loadError == nil else { done([]); return }
        if urgent { jobs.insert((samples, done), at: 0) } else { jobs.append((samples, done)) }
        pump()
    }

    private func pump() {
        guard !busy, let kit, !jobs.isEmpty else { return }
        busy = true
        let job = jobs.removeFirst()
        let options = DecodingOptions(task: .transcribe, language: "en", temperature: 0, temperatureFallbackCount: 1,
                                      usePrefillPrompt: true, skipSpecialTokens: true, wordTimestamps: true)
        Task {
            let results = await kit.transcribe(audioArrays: [job.samples], decodeOptions: options)
            let words = (results.first ?? nil)?.flatMap { $0.segments.flatMap { $0.words ?? [] } } ?? []
            DispatchQueue.main.async {
                self.busy = false
                job.done(words)
                self.pump()
            }
        }
    }
}

/// Streaming transcription with Whisper: the utterance so far is decoded again every
/// `partialInterval` seconds of new audio for partial updates, and once more when it ends.
/// Word times come back relative to the utterance and are moved onto the pipeline clock.
public final class WhisperTranscriber: SpeechTranscriber {
    public var onUpdate: ((TranscriptUpdate) -> Void)?
    private let engine: WhisperEngine
    private let partialInterval: Double
    private var samples: [Float] = []
    private var origin = 0.0
    private var generation = 0
    private var partialInFlight = false
    private var decodedCount = 0
    private var finished = true

    public init(engine: WhisperEngine, partialInterval: Double = 0.3) {
        self.engine = engine; self.partialInterval = partialInterval
    }

    public func begin(at time: Double) {
        generation += 1
        samples.removeAll(); origin = time; decodedCount = 0; partialInFlight = false; finished = false
    }

    public func append(_ frame: AudioFrame) {
        guard !finished else { return }
        if samples.isEmpty { origin = frame.start }
        samples += frame.samples
        guard !partialInFlight, samples.count - decodedCount >= Int(partialInterval * 16000) else { return }
        partialInFlight = true
        decodedCount = samples.count
        let current = generation
        engine.decode(samples, urgent: false) { [weak self] words in
            guard let self, current == self.generation else { return }
            self.partialInFlight = false
            guard !self.finished else { return }
            self.onUpdate?(TranscriptUpdate(words: self.convert(words), isFinal: false, time: MonotonicClock.now()))
        }
    }

    public func finish() {
        guard !finished else { return }
        finished = true
        let current = generation
        engine.decode(samples, urgent: true) { [weak self] words in
            guard let self, current == self.generation else { return }
            self.onUpdate?(TranscriptUpdate(words: self.convert(words), isFinal: true, time: MonotonicClock.now()))
        }
    }

    public func cancel() {
        generation += 1
        finished = true
    }

    private func convert(_ words: [WordTiming]) -> [TranscriptWord] {
        words.flatMap { word in
            Words.tokenize(word.word).map {
                TranscriptWord(text: $0, start: origin + Double(word.start), end: origin + Double(word.end), confidence: Double(word.probability))
            }
        }
    }
}
#endif
