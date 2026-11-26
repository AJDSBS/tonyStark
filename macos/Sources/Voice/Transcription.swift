import Foundation

/// One recognized word with its time span on the pipeline clock.
public struct TranscriptWord: Equatable, Sendable, Codable {
    public var text: String
    public var start: Double
    public var end: Double
    /// 0...1 where the recognizer reports it; 1 when it does not.
    public var confidence: Double

    public init(text: String, start: Double, end: Double, confidence: Double = 1) {
        self.text = text; self.start = start; self.end = end; self.confidence = confidence
    }
}

/// A partial or final hypothesis for the utterance being transcribed.
public struct TranscriptUpdate: Equatable, Sendable {
    public var words: [TranscriptWord]
    public var isFinal: Bool
    /// When the recognizer produced it, on the pipeline clock.
    public var time: Double

    public init(words: [TranscriptWord], isFinal: Bool, time: Double) {
        self.words = words; self.isFinal = isFinal; self.time = time
    }

    public var text: String { words.map(\.text).joined(separator: " ") }
}

/// Streaming on-device speech-to-text. The macOS implementations are WhisperKit and Apple
/// Speech with on-device recognition required; tests use `ScriptedTranscriber`.
/// Updates may arrive on any queue; the caller hops them onto its own.
public protocol SpeechTranscriber: AnyObject {
    var onUpdate: ((TranscriptUpdate) -> Void)? { get set }
    /// Starts a new utterance; anything from the previous one is dropped.
    func begin(at time: Double)
    func append(_ frame: AudioFrame)
    /// No more audio for this utterance. Exactly one final update follows, possibly later.
    func finish()
    /// Drops the utterance without a final update.
    func cancel()
}

/// A deterministic transcriber that "hears" words from a script. A word becomes visible in a
/// partial once audio past its end plus `partialDelay` has been appended, and the final
/// arrives `finalDelay` after `finish()` (released by `advance(to:)`). The bench gives it
/// the corpus ground truth passed through an error model, or real Whisper output for the clip.
public final class ScriptedTranscriber: SpeechTranscriber {
    public var onUpdate: ((TranscriptUpdate) -> Void)?
    public var script: [TranscriptWord]
    public var partialDelay: Double
    public var finalDelay: Double
    public private(set) var begun = 0
    private var utteranceStart: Double?
    private var heardUntil = 0.0
    private var lastPartialCount = 0
    private var finalDue: Double?

    public init(script: [TranscriptWord] = [], partialDelay: Double = 0.15, finalDelay: Double = 0.12) {
        self.script = script; self.partialDelay = partialDelay; self.finalDelay = finalDelay
    }

    public func begin(at time: Double) {
        utteranceStart = time; heardUntil = time; lastPartialCount = 0; finalDue = nil; begun += 1
    }

    public func append(_ frame: AudioFrame) {
        guard utteranceStart != nil, finalDue == nil else { return }
        heardUntil = max(heardUntil, frame.end)
        let words = visible(until: heardUntil - partialDelay)
        if words.count > lastPartialCount {
            lastPartialCount = words.count
            onUpdate?(TranscriptUpdate(words: words, isFinal: false, time: heardUntil))
        }
        advance(to: frame.end)
    }

    public func finish() {
        guard utteranceStart != nil, finalDue == nil else { return }
        finalDue = heardUntil + finalDelay
    }

    public func cancel() { utteranceStart = nil; finalDue = nil }

    /// Releases a final whose delay has passed.
    public func advance(to time: Double) {
        guard let due = finalDue, time >= due else { return }
        let words = visible(until: heardUntil, includingWordInProgress: true)
        utteranceStart = nil; finalDue = nil
        onUpdate?(TranscriptUpdate(words: words, isFinal: true, time: due))
    }

    /// Partials hold finished words. A final also holds a word that had begun when the audio
    /// stopped, as a recognizer transcribes what it heard of it.
    private func visible(until time: Double, includingWordInProgress: Bool = false) -> [TranscriptWord] {
        guard let start = utteranceStart else { return [] }
        return script.filter { ($0.start + $0.end) / 2 >= start && ($0.end <= time + 0.02 || (includingWordInProgress && $0.start <= time - 0.05)) }
    }
}
