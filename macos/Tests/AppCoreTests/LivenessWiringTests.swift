import XCTest
import AppCore
import Perception
@testable import Voice

/// The lip-sync and replay checks reach the voice pipeline through the app's own objects: the session records the face
/// tracker's mouth openings, and the pipeline reads them through the recorder the app hands to voice. The replay detector is
/// left off here because its weights are fitted to the corpus voices, not to this test's tones; it is covered by the voice scorecard.
final class LivenessWiringTests: XCTestCase {
    func testTheRecorderReturnsOnlyTheRequestedSpanAndForgetsOldReadings() {
        let recorder = MouthActivityRecorder(keepSeconds: 5)
        XCTAssertNil(recorder.mouthOpening(from: 0, to: 10))
        for i in 0..<100 { recorder.record(opening: 0.1, at: Double(i) / 10) }
        let span = recorder.mouthOpening(from: 8, to: 9) ?? []
        XCTAssertEqual(span.count, 11)
        XCTAssertNil(recorder.mouthOpening(from: 0, to: 3), "readings older than the window are gone")
        recorder.record(opening: .nan, at: 11)
        XCTAssertNil(recorder.mouthOpening(from: 10.5, to: 12), "a reading that is not a number is not kept")
    }

    private func speak(mouth: (Double) -> Double, say words: String = "jarvis pause the music") -> VoiceRig {
        let rig = VoiceRig(confirmation: ManualConfirmation(), start: 10)
        let recorder = MouthActivityRecorder()
        rig.pipeline.lips = recorder
        let clip = RigClip(f0: rig.owner, words: words.split(separator: " ").map(String.init))
        let envelope = LipSync.envelope(clip.samples, sampleRate: 16000, start: rig.now)
        let peak = envelope.level.max() ?? 0
        var t = rig.now
        while t < rig.now + Double(clip.samples.count) / 16000 {
            let index = min(envelope.level.count - 1, max(0, Int((t - rig.now) * 100)))
            recorder.record(opening: mouth(max(0, 1 - (peak - envelope.level[index]) / 45)), at: t)
            t += 1.0 / 30
        }
        rig.say(words, after: 1)
        return rig
    }

    private func lip(_ rig: VoiceRig) -> LipSyncResult? {
        for event in rig.events { if case .liveness(_, let evidence) = event { return evidence.lipSync } }
        return nil
    }

    func testAMouthThatMovesWithTheSpeechIsSyncedAndTheCommandRuns() throws {
        let rig = speak { 0.04 + 0.6 * $0 }
        XCTAssertEqual(try XCTUnwrap(lip(rig)).verdict, .synced)
        XCTAssertEqual(rig.executor.performed, [.spoken(.playPause)])
    }

    func testAMouthThatStaysShutWhileTheVoiceSpeaksIsUnsyncedAndTheCommandDoesNotRun() throws {
        let rig = speak { _ in 0.04 }
        XCTAssertEqual(try XCTUnwrap(lip(rig)).verdict, .unsynced)
        XCTAssertEqual(rig.executor.performed, [], "a voice with a face that is not speaking is a recording")
    }
}
