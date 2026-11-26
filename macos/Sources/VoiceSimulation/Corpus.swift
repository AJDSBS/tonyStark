import Foundation
import Voice

/// The synthetic voice corpus written by scripts/voice/generate-corpus.py.
public struct VoiceCorpus {
    public struct Segment: Codable, Equatable {
        public var text: String
        public var start: Double
        public var end: Double
        public var speaker: String?
    }

    public struct Clip: Codable, Equatable {
        public var id: String
        public var file: String
        public var role: String
        public var speaker: String
        public var owner: String?
        public var text: String
        public var segments: [Segment]
        public var speechStart: Double
        public var speechEnd: Double
        public var duration: Double
        public var condition: String?
        public var snrDb: Double?
        public var noise: String?
        public var rt60: Double?
        public var seed: Int
        public var set: String

        /// Words with times spread over each segment in proportion to their length.
        public var words: [TranscriptWord] {
            segments.flatMap { segment -> [TranscriptWord] in
                let tokens = Words.tokenize(segment.text)
                let letters = Double(tokens.reduce(0) { $0 + $1.count + 1 })
                var t = segment.start
                return tokens.map { token in
                    let length = (segment.end - segment.start) * Double(token.count + 1) / max(letters, 1)
                    defer { t += length }
                    return TranscriptWord(text: token, start: t, end: t + length)
                }
            }
        }

        /// The command text after the wake word, for clips that start with "jarvis".
        public var commandText: String? {
            guard segments.count >= 2, Words.tokenize(segments[0].text) == ["jarvis"] else { return nil }
            return segments.dropFirst().map(\.text).joined(separator: " ")
        }
    }

    public struct Manifest: Codable {
        public var version: Int
        public var sampleRate: Double
        public var seeds: [Int]
        public var enrollmentPrompts: [String]
        public var clips: [Clip]
    }

    public let directory: URL
    public let manifest: Manifest

    public init(directory: URL) throws {
        self.directory = directory
        manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
    }

    public func clips(role: String, seed: Int? = nil) -> [Clip] {
        manifest.clips.filter { $0.role == role && (seed == nil || $0.seed == seed) }
    }

    public func audio(_ clip: Clip) throws -> [Float] {
        try WAVFile.read(directory.appendingPathComponent(clip.file)).samples
    }
}

/// Embeddings computed outside Swift (scripts/voice/eval-ecapa.py), keyed by clip id.
public struct ExternalEmbeddings: Codable {
    public var model: String
    public var dimension: Int
    public var device: String?
    public var embeddings: [String: [Float]]

    public init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(ExternalEmbeddings.self, from: Data(contentsOf: url))
    }
}

/// Transcripts from a real recognizer (scripts/voice/eval-asr.py), keyed by clip id, with times relative to the clip.
public struct RecordedTranscripts: Codable {
    public struct Entry: Codable {
        public var text: String
        public var words: [Word]
    }

    public struct Word: Codable {
        public var word: String
        public var start: Double
        public var end: Double
        public var probability: Double?
    }

    public var model: String
    public var transcripts: [String: Entry]

    public init(contentsOf url: URL) throws {
        self = try JSONDecoder().decode(RecordedTranscripts.self, from: Data(contentsOf: url))
    }

    public func words(for id: String) -> [TranscriptWord]? {
        transcripts[id].map { entry in
            entry.words.flatMap { w in
                Words.tokenize(w.word).map { TranscriptWord(text: $0, start: w.start, end: w.end, confidence: w.probability ?? 1) }
            }
        }
    }
}

/// Hands back the embedding precomputed for the clip being played, so the pipeline scores the real model's output.
public final class LookupEmbedder: SpeakerEmbedder {
    public let modelID: String
    public let dimension: Int
    public var current: [Float]?

    public init(_ external: ExternalEmbeddings) { modelID = external.model; dimension = external.dimension }

    public func embed(_ samples: [Float], sampleRate: Double) -> [Float]? { current }
}
