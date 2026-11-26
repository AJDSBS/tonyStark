import Foundation
import Simulation
import Voice

/// Recognition errors applied to ground-truth words: substitutions (often by a similar-sounding
/// word), deletions and insertions, at a word error rate that rises as the signal-to-noise
/// ratio falls. The rates are assumptions, compared against real Whisper output in the PR.
public struct ASRErrorModel {
    public var cleanWER = 0.04
    public var noisyWER = 0.18
    /// Below this SNR the noisy rate applies; above 30 dB the clean rate.
    public var noisySNR = 6.0

    public init() {}

    public static let confusions: [String: [String]] = [
        "jarvis": ["jervis", "jarvas", "travis", "service", "jarvik", "harvest"],
        "close": ["clothes", "closed", "clove"], "window": ["windows", "widow", "win though"], "tab": ["tap", "tad", "cab"],
        "quit": ["quiet", "quick", "quits"], "mute": ["mood", "newt", "muted"], "next": ["nest", "text", "necks"],
        "pause": ["paws", "pose", "paused"], "play": ["pray", "plate", "played"], "volume": ["volumes", "column"],
        "scroll": ["scrawl", "stroll", "scrolls"], "down": ["town", "done"], "up": ["op", "app"], "safari": ["safary", "sapphire"],
        "send": ["sent", "sand", "spend"], "delete": ["deleted", "the lead"], "copy": ["coffee", "copied"], "paste": ["based", "taste"],
        "undo": ["and do", "undone"], "open": ["opened", "hoping"], "switch": ["which", "swish"], "minimize": ["minimise", "minimized"],
        "spotify": ["spot if i"], "finder": ["binder", "find her"], "music": ["musik", "muse it"], "track": ["truck", "trick"],
        "song": ["sun", "sung"], "this": ["these", "his"], "that": ["than", "the"], "there": ["their", "they're"], "here": ["hear", "her"],
        "save": ["safe", "saved"]
    ]

    public func rate(snr: Double?) -> Double {
        guard let snr else { return cleanWER }
        let x = max(0, min(1, (30 - snr) / (30 - noisySNR)))
        return cleanWER + (noisyWER - cleanWER) * x
    }

    public func corrupt(_ words: [TranscriptWord], snr: Double?, random: inout SeededRandom) -> [TranscriptWord] {
        corrupt(words, wer: rate(snr: snr), random: &random)
    }

    public func corrupt(_ words: [TranscriptWord], wer: Double, random: inout SeededRandom) -> [TranscriptWord] {
        var out: [TranscriptWord] = []
        for word in words {
            guard random.chance(wer) else { out.append(word); continue }
            let kind = random.uniform()
            if kind < 0.6 {
                let options = Self.confusions[word.text] ?? [Self.misspell(word.text, random: &random)]
                let replacement = options[random.int(0...(options.count - 1))]
                let parts = replacement.split(separator: " ").map(String.init)
                let span = (word.end - word.start) / Double(parts.count)
                for (i, p) in parts.enumerated() {
                    out.append(TranscriptWord(text: p, start: word.start + span * Double(i), end: word.start + span * Double(i + 1), confidence: 0.6))
                }
            } else if kind < 0.85 {
                continue
            } else {
                out.append(word)
                let filler = ["uh", "the", "a", "and", "um"][random.int(0...4)]
                out.append(TranscriptWord(text: filler, start: word.end, end: word.end + 0.05, confidence: 0.4))
            }
        }
        return out
    }

    static func misspell(_ word: String, random: inout SeededRandom) -> String {
        guard word.count > 3 else { return word + "s" }
        var letters = Array(word)
        let i = random.int(1...(letters.count - 1))
        if random.chance(0.5) { letters.remove(at: i) } else { letters.insert(letters[i], at: i) }
        return String(letters)
    }
}
