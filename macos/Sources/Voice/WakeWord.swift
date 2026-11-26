import Foundation

/// The wake word was heard. Times are on the pipeline clock.
public struct WakeDetection: Equatable, Sendable {
    /// Where the utterance containing the wake word began (voice activity onset).
    public var utteranceStart: Double
    public var keywordStart: Double
    public var keywordEnd: Double
    public var confidence: Double
    /// What the recognizer heard for the wake word.
    public var heard: String

    public init(utteranceStart: Double, keywordStart: Double, keywordEnd: Double, confidence: Double, heard: String) {
        self.utteranceStart = utteranceStart; self.keywordStart = keywordStart; self.keywordEnd = keywordEnd
        self.confidence = confidence; self.heard = heard
    }
}

/// Streaming PCM in, wake detections with timestamps out. The shipped detector is
/// `KeywordSpotter` (voice activity + on-device transcription); an acoustic model such as
/// openWakeWord or Porcupine could sit behind the same protocol if its licence allowed.
public protocol WakeWordDetector: AnyObject {
    func process(_ frame: AudioFrame) -> [WakeDetection]
    func reset()
}

/// Decides whether a transcript starts with "Jarvis".
///
/// Accepted: "jarvis" and recognizer spellings of it, alone or after one greeting
/// ("hey", "ok"), as the first word of the utterance. Rejected: the wake word in the middle of
/// a sentence ("…and Jarvis said…"), and near misses that differ by one letter but are real
/// words ("Jarvik", "Travis", "service"). Spellings that sound the same, such as "Jervis",
/// are accepted because a recognizer cannot tell them apart, and so are the voiced-initial
/// mishearings Whisper produces for it: d + vowel + "rv" + vowel + s/sh ("Darvis", "Dervis",
/// "Darvish", "Dorvus"). Every such form is a name or rare word, and it still has to open the utterance.
public struct KeywordMatcher: Equatable, Sendable {
    public var keyword = "jarvis"
    public var accepted: Set<String> = ["jarvis", "jervis", "jarvas", "jarvus", "jarviss", "jarves", "javis", "jarviz", "jarvi", "jarvisa"]
    public var nearMisses: Set<String> = ["jarvik", "jarvic", "travis", "davis", "mavis", "marvis", "purvis", "service", "nervous", "harvest",
                                          "marvin", "jars", "jarring", "jarrod", "garvis", "harvis", "carvis", "parvis", "avis", "jarred"]
    public var greetings: Set<String> = ["hey", "ok", "okay", "hi", "yo", "um", "uh", "oh"]
    /// Words the recognizer marks below this are not trusted as the wake word.
    public var minimumConfidence = 0.3
    /// Real words and names that sound close to "Jarvis" and must never wake it, checked before
    /// any sound-alike rule. Kept apart from `nearMisses` so the phonetic rule can be audited
    /// against it: every entry is a real word or name, and those that fit `soundsLikeJarvis` are why it is here.
    public var negatives: Set<String> = ["jarvik", "jarvic", "jarvick", "travis", "travers", "davis", "davies", "mavis", "marvis", "purvis",
                                         "service", "services", "nervous", "harvest", "harvey", "marvin", "marvel", "jars", "jarring", "jarrod",
                                         "jared", "jarred", "garvis", "garvey", "harvis", "carvis", "parvis", "avis", "jervois", "darwin",
                                         "jarvie", "gervase", "elvis", "curves", "serves", "nerves", "starves", "carves", "jarful", "travels",
                                         "darvon", "jervey", "gervais", "jarvison", "larvis", "larva", "larvae"]
    /// Recognizer spellings of "Jarvis" that faster-whisper small.en produced on development seed 0
    /// of the synthetic corpus and that no other rule here accepts, accepted as the first word like
    /// `accepted`. None is an English word or a common name; `negatives` still wins over them.
    public var learned: Set<String> = ["charvis", "jargis", "jargas", "jurtis", "jarus", "darkus"]

    public init() {}

    /// The index of the wake word in `words`, or nil. A spelling the recognizer splits in two
    /// ("jar vis", "jarv is") counts when the two halves together are the wake word.
    public func match(_ words: [TranscriptWord]) -> Int? {
        for (index, word) in words.prefix(2).enumerated() {
            let token = Words.tokenize(word.text).joined()
            if index == 0, greetings.contains(token), words.count > 1 { continue }
            if isKeyword(token) { return word.confidence >= minimumConfidence ? index : nil }
            if index + 1 < words.count, word.confidence >= minimumConfidence, words[index + 1].confidence >= minimumConfidence,
               isSplitKeyword(token, Words.tokenize(words[index + 1].text).joined()) { return index }
            return nil
        }
        return nil
    }

    public func isKeyword(_ token: String) -> Bool {
        if accepted.contains(token) || learned.contains(token) { return true }
        if nearMisses.contains(token) || negatives.contains(token) { return false }
        if Self.soundsLikeKeyword(token) { return true }
        if Self.soundsLikeJarvis(token) { return true }
        guard token.hasPrefix("j") else { return false }
        return token.count >= 5 && Words.editDistance(token, keyword) <= 1
    }

    /// "jar" + "vis" and the like: a short first half that starts like the wake word and a second
    /// half of at most four letters, which together sound like it.
    func isSplitKeyword(_ first: String, _ second: String) -> Bool {
        guard first.count >= 3, first.count <= 4, !second.isEmpty, second.count <= 4,
              ["jar", "jer", "dar", "der", "jav", "dja"].contains(where: first.hasPrefix) else { return false }
        return isKeyword(first + second)
    }

    /// The shape of "Jarvis" as a recognizer spells it: an onset of j, dj, dg, d (Whisper's voiced
    /// mishearing) or a soft g; one or two vowels; r; v, f, b or w; one or two vowels; then s, ss, z,
    /// sh or ce at the end, five to eight letters in all. "Jarvis", "Jervis", "Darvish", "Jarvus",
    /// "Djarvis" and "Jarviz" fit. "Travis", "service", "Jarvik", "Davis", "Marvin", "drives" (no
    /// vowel before the r) and "derives" (a vowel between r and v) do not; real words and names that
    /// do fit are listed in `negatives`.
    public static func soundsLikeJarvis(_ token: String) -> Bool {
        let letters = Array(token)
        guard letters.count >= 5, letters.count <= 8 else { return false }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        var i = 0
        if letters.starts(with: ["d", "j"]) || letters.starts(with: ["d", "g"]) { i = 2 }
        else if letters[0] == "j" || letters[0] == "d" { i = 1 }
        else if letters[0] == "g", "eiy".contains(letters[1]) { i = 1 }
        else { return false }
        func vowelRun() -> Bool {
            let start = i
            while i < letters.count, vowels.contains(letters[i]) || (i > start && letters[i] == "y") { i += 1 }
            return i - start >= 1 && i - start <= 2
        }
        guard vowelRun(), i < letters.count, letters[i] == "r" else { return false }
        i += 1
        guard i < letters.count, "vfbw".contains(letters[i]) else { return false }
        i += 1
        guard vowelRun() else { return false }
        let tail = String(letters[i...])
        return ["s", "ss", "z", "sh", "ce"].contains(tail)
    }

    static func soundsLikeKeyword(_ token: String) -> Bool {
        let letters = Array(token)
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        guard letters.count >= 6, letters.count <= 7, letters[0] == "d", vowels.contains(letters[1]), letters[2] == "r", letters[3] == "v",
              vowels.contains(letters[4]) else { return false }
        let tail = String(letters[5...])
        return tail == "s" || tail == "sh" || tail == "ss"
    }
}

/// The wake detector Tony Stark ships: a voice activity gate in front of an on-device
/// transcriber, matching "Jarvis" at the start of each utterance. Speech that does not start
/// with the wake word is dropped after a few words, so the transcriber only runs briefly on
/// ordinary conversation.
public final class KeywordSpotter: WakeWordDetector {
    public var matcher: KeywordMatcher
    public var vad: VoiceActivityDetector
    public let transcriber: SpeechTranscriber
    /// Audio before the onset that is still sent to the recognizer, so the first phoneme is not clipped.
    public var lookBack = 0.15
    /// Words after which an utterance without the wake word is abandoned.
    public var giveUpAfterWords = 3
    private var history = AudioHistory(capacity: 2)
    private var utteranceStart: Double?
    private var active = false
    private var feeding = false
    private var fedUntil = 0.0
    private var detected = false
    private var queuedOnset: Double?
    private var pending: [WakeDetection] = []

    public init(transcriber: SpeechTranscriber, matcher: KeywordMatcher = KeywordMatcher(),
                vad: VoiceActivityDetector = VoiceActivityDetector()) {
        self.transcriber = transcriber; self.matcher = matcher; self.vad = vad
        transcriber.onUpdate = { [weak self] update in self?.receive(update) }
    }

    public func reset() {
        if active { transcriber.cancel() }
        active = false; feeding = false; detected = false; utteranceStart = nil; queuedOnset = nil
        pending.removeAll(); vad.reset(); history.removeAll()
    }

    public func process(_ frame: AudioFrame) -> [WakeDetection] {
        history.append(frame)
        for event in vad.process(frame) {
            switch event {
            case .speechStarted(let at):
                if active, !feeding { queuedOnset = at } else { start(at: at) }
            case .speechEnded(_, let end, _):
                if active, feeding {
                    transcriber.append(history.frame(from: fedUntil, to: end + 0.05))
                    feeding = false
                    transcriber.finish()
                }
            }
        }
        if active, feeding, frame.end > fedUntil {
            transcriber.append(history.frame(from: fedUntil, to: frame.end))
            fedUntil = frame.end
        }
        if let scripted = transcriber as? ScriptedTranscriber { scripted.advance(to: frame.end) }
        if !active, let onset = queuedOnset {
            queuedOnset = nil
            if vad.isSpeaking || history.end - onset < 1.5 { start(at: onset) }
            if feeding, history.end > fedUntil {
                transcriber.append(history.frame(from: fedUntil, to: history.end))
                fedUntil = history.end
            }
        }
        defer { pending.removeAll() }
        return pending
    }

    /// A new utterance: the recognizer starts `lookBack` before the onset. An onset that comes
    /// while the previous utterance's final transcript is still due waits for it, so a pause
    /// inside "Jarvis … close the window" cannot cancel the wake word.
    private func start(at onset: Double) {
        if active { transcriber.cancel() }
        utteranceStart = onset; active = true; feeding = true; detected = false
        fedUntil = onset - lookBack
        transcriber.begin(at: fedUntil)
    }

    private func receive(_ update: TranscriptUpdate) {
        guard active, !detected, let start = utteranceStart else { return }
        if let index = matcher.match(update.words) {
            let word = update.words[index]
            detected = true
            pending.append(WakeDetection(utteranceStart: start, keywordStart: word.start, keywordEnd: word.end,
                                         confidence: word.confidence, heard: word.text))
            transcriber.cancel(); active = false; feeding = false
        } else if update.isFinal || update.words.count >= giveUpAfterWords {
            if !update.isFinal { transcriber.cancel() }
            active = false; feeding = false
        }
    }
}
