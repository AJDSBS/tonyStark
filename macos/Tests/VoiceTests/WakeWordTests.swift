import XCTest
@testable import Voice
import VoiceSimulation

final class WakeWordTests: XCTestCase {
    private func words(_ text: String, confidence: Double = 1) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { TranscriptWord(text: String($1), start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3, confidence: confidence) }
    }

    func testMatcherAcceptsTheWakeWordAtTheStartOnly() {
        let m = KeywordMatcher()
        XCTAssertEqual(m.match(words("Jarvis, close the window")), 0)
        XCTAssertEqual(m.match(words("hey jarvis close the window")), 1)
        XCTAssertEqual(m.match(words("Jervis pause")), 0, "sounds the same; a recognizer cannot tell")
        XCTAssertEqual(m.match(words("jarvi open safari")), 0)
        for heard in ["Darvis, mute", "Dervis pause", "Darvish, open notes", "dorvus scroll down"] {
            XCTAssertEqual(m.match(words(heard)), 0, heard)
        }
        for miss in ["Davis, mute", "Doris said", "derives from it", "dervishes dance", "drives home"] {
            XCTAssertNil(m.match(words(miss)), miss)
        }
        for miss in ["Jarvik is a name", "Travis said", "service the car", "nervous", "jars of jam", "Davis won", "Marvin is here", "harvest moon"] {
            XCTAssertNil(m.match(words(miss)), miss)
        }
        XCTAssertNil(m.match(words("and jarvis said hello")), "mid-sentence mentions are not commands")
        XCTAssertNil(m.match(words("hey")), "a greeting alone is not the wake word")
        XCTAssertNil(m.match(words("jarvis", confidence: 0.1)))
    }

    func testSpotterReportsTheKeywordTimesFromStreamingAudio() {
        let clip = SpokenClip(f0: 130, words: ["jarvis", "close", "the", "window"], gapAfterFirst: 0.3)
        let spotter = KeywordSpotter(transcriber: ScriptedTranscriber(script: clip.words, partialDelay: 0.2, finalDelay: 0.1))
        var detections: [WakeDetection] = []
        var i = 0
        while i < clip.samples.count {
            let end = min(clip.samples.count, i + 320)
            detections += spotter.process(AudioFrame(samples: Array(clip.samples[i..<end]), start: Double(i) / 16000))
            i = end
        }
        XCTAssertEqual(detections.count, 1)
        XCTAssertEqual(detections.first?.keywordEnd ?? 0, clip.words[0].end, accuracy: 1e-9)
        XCTAssertEqual(detections.first?.utteranceStart ?? 0, clip.words[0].start, accuracy: 0.06)
    }

    func testSpotterIgnoresSpeechWithoutTheKeywordAndStopsTranscribingIt() {
        let clip = SpokenClip(f0: 130, words: ["travis", "said", "he", "would", "be", "late"])
        let transcriber = ScriptedTranscriber(script: clip.words, partialDelay: 0.2, finalDelay: 0.1)
        let spotter = KeywordSpotter(transcriber: transcriber)
        var detections: [WakeDetection] = []
        var i = 0
        while i < clip.samples.count {
            let end = min(clip.samples.count, i + 320)
            detections += spotter.process(AudioFrame(samples: Array(clip.samples[i..<end]), start: Double(i) / 16000))
            i = end
        }
        XCTAssertTrue(detections.isEmpty)
        XCTAssertEqual(transcriber.begun, 1)
    }

    func testAPauseInsideTheWakeWordDoesNotLoseIt() {
        let first = SpokenClip(f0: 130, words: ["jarvis"], tail: 0.5)
        let second = SpokenClip(f0: 130, words: ["mute"], lead: 0.02)
        let clip = first + second
        let spotter = KeywordSpotter(transcriber: ScriptedTranscriber(script: clip.words, partialDelay: 0.6, finalDelay: 0.3))
        var detections: [WakeDetection] = []
        var i = 0
        while i < clip.samples.count {
            let end = min(clip.samples.count, i + 320)
            detections += spotter.process(AudioFrame(samples: Array(clip.samples[i..<end]), start: Double(i) / 16000))
            i = end
        }
        XCTAssertEqual(detections.count, 1, "the final for 'jarvis' arrives after the next onset and must still count")
    }
}
