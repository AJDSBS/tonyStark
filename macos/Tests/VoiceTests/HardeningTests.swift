import XCTest
import Perception
@testable import Voice
import VoiceSimulation

private let alwaysReplay = ReplayDetector(mean: Array(repeating: 0, count: ReplayFeatures.count), deviation: Array(repeating: 1, count: ReplayFeatures.count),
                                          weights: Array(repeating: 0, count: ReplayFeatures.count), bias: 20, source: "test")
private let neverReplay = ReplayDetector(mean: alwaysReplay.mean, deviation: alwaysReplay.deviation, weights: alwaysReplay.weights, bias: -20, source: "test")

final class FusedEmbeddingTests: XCTestCase {
    final class Fixed: SpeakerEmbedder {
        let modelID: String, dimension: Int, print: [Float]?
        init(_ id: String, _ print: [Float]?) { modelID = id; self.print = print; dimension = print?.count ?? 3 }
        func embed(_ samples: [Float], sampleRate: Double) -> [Float]? { print }
    }

    func testTheFusedPrintIsBothPartsNormalisedAndJoined() {
        let a: [Float] = [3, 0, 4], b: [Float] = [0, 2]
        let fused = ConcatenatedSpeakerEmbedder([Fixed("a", a), Fixed("b", b)])
        XCTAssertEqual(fused.modelID, "a+b")
        XCTAssertEqual(fused.dimension, 5)
        let print = fused.embed([0], sampleRate: 16000)!
        let half = Float(1 / 2.0.squareRoot())
        for (x, y) in zip(print, [0.6 * half, 0, 0.8 * half, 0, half]) { XCTAssertEqual(x, y, accuracy: 1e-6) }
        XCTAssertEqual(ConcatenatedSpeakerEmbedder.fuse([a, b]), print)
        XCTAssertNil(ConcatenatedSpeakerEmbedder([Fixed("a", a), Fixed("b", nil)]).embed([0], sampleRate: 16000), "one part failing fails the print")
    }

    func testTheShippedFusedCohortMatchesItsParts() {
        XCTAssertEqual(ShippedCohort.campplusEmbeddings.count, ShippedCohort.embeddings.count)
        XCTAssertGreaterThanOrEqual(ShippedCohort.embeddings.count, 300)
        XCTAssertEqual(ShippedCohort.fusedEmbeddings.first?.count, ShippedCohort.fusedDimension)
        XCTAssertEqual(ShippedCohort.fusedEmbeddings[0], ConcatenatedSpeakerEmbedder.fuse([ShippedCohort.embeddings[0], ShippedCohort.campplusEmbeddings[0]]))
        XCTAssertEqual(ShippedCohort.embeddings(for: ShippedCohort.fusedModel)?.count, ShippedCohort.embeddings.count)
        XCTAssertNil(ShippedCohort.embeddings(for: "unknown"))
    }
}

final class SpeakerSessionTests: XCTestCase {
    private func quality(voiced: Double, snr: Double) -> SignalQuality {
        SignalQuality(speechDB: -20, noiseDB: -20 - snr, clippedFraction: 0, peak: 0.5, voicedDuration: voiced, duration: voiced + 1)
    }

    func testLongerCleanerSpeechCountsForMore() {
        XCTAssertGreaterThan(SpeakerEvidence.weight(of: quality(voiced: 2, snr: 30)), SpeakerEvidence.weight(of: quality(voiced: 0.6, snr: 30)))
        XCTAssertGreaterThan(SpeakerEvidence.weight(of: quality(voiced: 2, snr: 30)), SpeakerEvidence.weight(of: quality(voiced: 2, snr: 8)))
        XCTAssertEqual(SpeakerEvidence.weight(of: quality(voiced: 9, snr: 40)), 2.5, accuracy: 1e-9, "capped")
    }

    func testAveragingLeansTowardTheHeavierPrint() {
        let a = PitchEmbedder.bump(120), b = PitchEmbedder.bump(160)
        XCTAssertEqual(SpeakerEvidence.average([SpeakerEvidence(embedding: a, weight: 1, time: 0)]), a)
        let mean = SpeakerEvidence.average([SpeakerEvidence(embedding: a, weight: 3, time: 0), SpeakerEvidence(embedding: b, weight: 1, time: 1)])!
        XCTAssertGreaterThan(Vector.dot(mean, a), Vector.dot(mean, b))
        XCTAssertEqual(Vector.dot(mean, mean), 1, accuracy: 1e-5)
        XCTAssertNil(SpeakerEvidence.average([]))
    }
}

final class TemplateAdaptationTests: XCTestCase {
    let embedder = PitchEmbedder()
    let cohort = PitchEmbedder.cohort(avoiding: 120)
    let live = AdaptationEvidence(facePresent: true, liveness: .live, replayProbability: 0.01)

    private func enrolled() throws -> SpeakerTemplate {
        try ThresholdCalibration.calibrate(modelID: embedder.modelID, enrollment: (0..<6).map { PitchEmbedder.bump(120 * (1 + 0.01 * Double($0))) }, cohort: cohort)
    }

    func testAConfidentLiveOwnerCommandMovesThePrintAndKeepsTheOriginal() throws {
        let template = try enrolled()
        guard case .updated(let adapted) = TemplateAdapter.update(template, with: PitchEmbedder.bump(122), evidence: live, cohort: cohort) else {
            return XCTFail("a confident owner command should be learned from")
        }
        XCTAssertNotEqual(adapted.centroid, template.centroid)
        XCTAssertLessThanOrEqual(1 - Vector.dot(adapted.centroid, template.centroid), TemplateAdaptationPolicy.standard.maximumStep + 1e-6)
        XCTAssertGreaterThanOrEqual(adapted.threshold, template.threshold, "adapting never lowers the bar")
        XCTAssertEqual(adapted.adaptation?.originalCentroid, template.centroid)
        XCTAssertEqual(TemplateAdapter.original(adapted).centroid, template.centroid)
        XCTAssertEqual(TemplateAdapter.original(adapted).threshold, template.threshold)
    }

    func testNothingIsLearnedWithoutFullLivenessOrFromOtherVoices() throws {
        let template = try enrolled()
        let owner = PitchEmbedder.bump(122)
        let cases: [(AdaptationEvidence, [Float], String)] = [
            (AdaptationEvidence(facePresent: false, liveness: .live, replayProbability: 0.01), owner, "no face"),
            (AdaptationEvidence(facePresent: true, liveness: .suspectedReplay(.lipsNotMoving), replayProbability: 0.01), owner, "lips"),
            (AdaptationEvidence(facePresent: true, liveness: .live, replayProbability: 0.5), owner, "replay probability"),
            (AdaptationEvidence(facePresent: true, liveness: .notChecked, replayProbability: nil), owner, "unmeasured"),
            (live, PitchEmbedder.bump(230), "impostor"),
            (live, PitchEmbedder.bump(150), "a near voice")
        ]
        for (evidence, print, label) in cases {
            guard case .skipped = TemplateAdapter.update(template, with: print, evidence: evidence, cohort: cohort) else { return XCTFail(label) }
        }
        var off = TemplateAdaptationPolicy.standard
        off.enabled = false
        guard case .skipped = TemplateAdapter.update(template, with: owner, evidence: live, cohort: cohort, policy: off) else { return XCTFail("off") }
    }

    func testAStreamOfUpdatesIsCappedPerDayAndCannotWalkThePrintAway() throws {
        var template = try enrolled()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var updates = 0, skippedForTheDay = false
        for i in 0..<200 {
            let drifting = PitchEmbedder.bump(121 + Double(i % 7) * 0.8)
            let now = start.addingTimeInterval(Double(i) * 600)
            switch TemplateAdapter.update(template, with: drifting, evidence: live, cohort: cohort, now: now) {
            case .updated(let t): template = t; updates += 1
            case .skipped(let why): if why.contains("daily") { skippedForTheDay = true }
            }
            let recent = template.adaptation?.updates.filter { now.timeIntervalSince($0) < 24 * 3600 }.count ?? 0
            XCTAssertLessThanOrEqual(recent, TemplateAdaptationPolicy.standard.maximumPerDay)
        }
        XCTAssertGreaterThan(updates, 0)
        XCTAssertTrue(skippedForTheDay)
        let original = try XCTUnwrap(template.adaptation?.originalCentroid)
        XCTAssertLessThanOrEqual(1 - Vector.dot(original, template.centroid), TemplateAdaptationPolicy.standard.maximumDrift + 1e-6)
        XCTAssertLessThanOrEqual(template.adaptation?.accepted.count ?? 0, TemplateAdaptationPolicy.standard.maximumStored)
        XCTAssertGreaterThanOrEqual(template.threshold, try enrolled().threshold)
    }
}

final class LivenessTests: XCTestCase {
    private func lips(_ verdict: LipSyncResult.Verdict) -> LipSyncResult { LipSyncResult(verdict: verdict, correlation: 0, lag: 0, samples: 30, movement: 0.1) }

    func testThePolicyTable() {
        let policy = LivenessPolicy()
        func decide(_ p: Double?, _ l: LipSyncResult.Verdict?, mode: PresencePolicy.Mode = .strict) -> LivenessDecision {
            policy.evaluate(LivenessEvidence(replayProbability: p, lipSync: l.map(lips)), mode: mode)
        }
        XCTAssertEqual(decide(nil, nil), .notChecked)
        XCTAssertEqual(decide(0.1, nil), .live)
        XCTAssertEqual(decide(0.1, .synced), .live)
        XCTAssertEqual(decide(0.1, .inconclusive), .live)
        XCTAssertEqual(decide(0.1, .unsynced), .suspectedReplay(.lipsNotMoving))
        XCTAssertEqual(decide(0.95, .synced), .live, "moving lips vouch for a borderline spectrum")
        XCTAssertEqual(decide(0.95, nil), .suspectedReplay(.loudspeakerUnconfirmed))
        XCTAssertEqual(decide(0.95, .unsynced), .suspectedReplay(.lipsNotMoving))
        XCTAssertEqual(decide(0.995, .synced), .suspectedReplay(.loudspeaker))
        XCTAssertEqual(decide(0.1, .unsynced, mode: .voiceOnly), .live, "voice-only mode does not use the camera")
        var off = policy
        off.enabled = false
        XCTAssertEqual(off.evaluate(LivenessEvidence(replayProbability: 1), mode: .strict), .notChecked)
    }

    func testASuspectedReplayIsNeverAuthorized() {
        let a = CommandAuthorizer()
        XCTAssertEqual(a.authorize(tier: .safe, speaker: .owner(score: 9), guestSession: nil, presence: .present, liveness: .suspectedReplay(.loudspeaker), now: 1),
                       .denied(.notOwner))
        XCTAssertEqual(a.authorize(tier: .safe, speaker: .owner(score: 9), guestSession: nil, presence: .present, liveness: .live, now: 1),
                       a.authorize(tier: .safe, speaker: .owner(score: 9), guestSession: nil, presence: .present, now: 1))
        XCTAssertEqual(a.authorizeMeta(speaker: .owner(score: 9), presence: .present, liveness: .suspectedReplay(.lipsNotMoving)), .denied(.ownerOnly))
        XCTAssertEqual(a.authorizeMeta(speaker: .owner(score: 9), presence: .present, liveness: .notChecked), .allowed(needsConfirmation: false))
    }

    func testReplayFeaturesAndTheShippedDetector() {
        XCTAssertNil(ReplayFeatures.compute(SyntheticSpeech.voice(f0: 120, duration: 0.05)))
        let speech = SyntheticSpeech.silence(0.3) + SyntheticSpeech.voice(f0: 120, duration: 2) + SyntheticSpeech.silence(0.3)
        let features = try? XCTUnwrap(ReplayFeatures.compute(speech))
        XCTAssertEqual(features?.count, ReplayFeatures.count)
        XCTAssertEqual(ReplayDetector.standard.weights.count, ReplayFeatures.count)
        let p = ReplayDetector.standard.replayProbability(speech) ?? -1
        XCTAssertTrue((0...1).contains(p))
        XCTAssertEqual(alwaysReplay.replayProbability(speech) ?? 0, 1, accuracy: 1e-6)
    }

    func testAFittedDetectorSeparatesItsTrainingClasses() {
        let live = (0..<20).map { i in ReplayDetectorTraining.Sample(features: (0..<ReplayFeatures.count).map { Double(($0 + i) % 3) }, replay: false, id: "l\(i)") }
        let replay = (0..<20).map { i in ReplayDetectorTraining.Sample(features: (0..<ReplayFeatures.count).map { Double(($0 + i) % 3) + ($0 == 10 ? -8 : 0) }, replay: true, id: "r\(i)") }
        let detector = ReplayDetectorTraining.fit(live + replay, source: "test")
        XCTAssertLessThan(live.map { detector.probability($0.features) }.max()!, 0.5)
        XCTAssertGreaterThan(replay.map { detector.probability($0.features) }.min()!, 0.5)
    }
}

final class LipSyncTests: XCTestCase {
    let start = 10.0
    lazy var audio = SyntheticSpeech.silence(0.5) + SyntheticSpeech.voice(f0: 130, duration: 2.2) + SyntheticSpeech.silence(0.5, seed: 4)

    private func mouth(every step: Double = 1.0 / 30, _ opening: (Double) -> Double) -> [MouthSample] {
        stride(from: start, to: start + 3.2, by: step).map { MouthSample(time: $0, opening: opening($0 - start)) }
    }

    private func syllables(_ t: Double, period: Double = 0.22, shift: Double = 0) -> Double {
        let s = t - 0.5 - shift
        guard s >= 0, s < 2.2 else { return 0.02 }
        let position = s.truncatingRemainder(dividingBy: period) / period
        return 0.02 + 0.4 * max(0, sin(Double.pi * min(1, position * 1.15)))
    }

    func testAMouthMovingWithTheSpeechIsInSync() {
        let result = LipSync.score(audio: audio, sampleRate: 16000, start: start, mouth: mouth { self.syllables($0, shift: 0.04) })
        XCTAssertEqual(result.verdict, .synced, "\(result)")
        XCTAssertEqual(result.lag, 0.04, accuracy: 0.03)
    }

    func testAStillOrUnrelatedMouthIsNot() {
        let still = LipSync.score(audio: audio, sampleRate: 16000, start: start, mouth: mouth { 0.03 + 0.002 * sin($0 * 40) })
        XCTAssertEqual(still.verdict, .unsynced, "\(still)")
        let other = LipSync.score(audio: audio, sampleRate: 16000, start: start, mouth: mouth { self.syllables($0 + 0.9, period: 0.37) })
        XCTAssertNotEqual(other.verdict, .synced, "\(other)")
    }

    func testTooFewReadingsSayNothing() {
        let sparse = LipSync.score(audio: audio, sampleRate: 16000, start: start, mouth: mouth(every: 0.5) { self.syllables($0) })
        XCTAssertEqual(sparse.verdict, .inconclusive)
        XCTAssertEqual(LipSync.score(audio: [], sampleRate: 16000, start: start, mouth: []).verdict, .inconclusive)
    }
}

final class WakeHardeningTests: XCTestCase {
    private func words(_ text: String) -> [TranscriptWord] {
        text.split(separator: " ").enumerated().map { TranscriptWord(text: String($1), start: Double($0) * 0.4, end: Double($0) * 0.4 + 0.3) }
    }

    func testSplitSpellingsOfTheWakeWordCount() {
        let m = KeywordMatcher()
        XCTAssertEqual(m.match(words("jar vis close the window")), 0)
        XCTAssertEqual(m.match(words("Jarv is, pause")), 0)
        XCTAssertEqual(m.match(words("hey jar vis mute")), 1)
        XCTAssertNil(m.match(words("jar of pickles")))
        XCTAssertNil(m.match(words("dark vision")))
    }

    func testTheSoundAlikeShapeAndItsNegatives() {
        for heard in ["jarvis", "jervis", "darvish", "djarvis", "jarviz", "jarvus", "gervis"] {
            XCTAssertTrue(KeywordMatcher.soundsLikeJarvis(heard), heard)
        }
        for other in ["travis", "service", "drives", "derives", "davis", "marvin", "jarv", "jarvissimo"] {
            XCTAssertFalse(KeywordMatcher.soundsLikeJarvis(other), other)
        }
        let m = KeywordMatcher()
        for name in m.negatives { XCTAssertFalse(m.isKeyword(name), name) }
        for heard in ["Elvis is alive", "Harvey called", "Jarvie phoned", "Gervais said", "Purvis is here", "nerves of steel"] {
            XCTAssertNil(m.match(words(heard)), heard)
        }
    }

    func testLearnedSpellingsWakeIt() {
        var m = KeywordMatcher()
        XCTAssertNil(m.match(words("chavez open notes")))
        m.learned = ["chavez"]
        XCTAssertEqual(m.match(words("chavez open notes")), 0)
    }
}

final class EnrollmentHardeningTests: XCTestCase {
    private func session(prompts: [String] = Array(EnrollmentPrompts.standard.prefix(4)), replay: ReplayDetector? = nil) -> EnrollmentSession {
        EnrollmentSession(embedder: PitchEmbedder(), cohort: PitchEmbedder.cohort(avoiding: 120), store: MemoryTemplateStore(), prompts: prompts, replayDetector: replay)
    }

    private func phrase(_ f0: Double = 120, voiced: Double = 2, pad: Double = 0.4) -> [Float] {
        SyntheticSpeech.silence(pad, noise: 0.0005) + SyntheticSpeech.voice(f0: f0, duration: voiced) + SyntheticSpeech.silence(pad, noise: 0.0005, seed: 3)
    }

    func testARecordingThatIsMostlySilenceIsReadAgain() {
        let s = session()
        s.submit(recording: phrase(voiced: 1.6, pad: 4), sampleRate: 16000)
        guard case .reviewing(0, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.problems.contains { if case .mostlySilence = $0 { return true } else { return false } }, "\(review.problems)")
        XCTAssertTrue(review.advice.contains("silence"))
    }

    func testShortPhrasesNeedOnlyAShortWord() {
        let s = session(prompts: ["Jarvis."] + Array(EnrollmentPrompts.standard.prefix(3)))
        XCTAssertTrue(EnrollmentPrompts.isShort("Jarvis."))
        XCTAssertFalse(EnrollmentPrompts.isShort(EnrollmentPrompts.standard[0]))
        s.submit(recording: phrase(voiced: 0.5, pad: 1.2), sampleRate: 16000)
        guard case .reviewing(0, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.accepted, "\(review.problems)")
        let long = session()
        long.submit(recording: phrase(voiced: 0.5, pad: 1.2), sampleRate: 16000)
        guard case .reviewing(0, let refused) = long.state else { return XCTFail("\(long.state)") }
        XCTAssertTrue(refused.problems.contains(.tooShort))
    }

    func testAutoRepromptExplainsAndSwapsAPhraseThatKeepsFailing() {
        let s = session()
        s.autoReprompt = true
        let first = s.currentPrompt
        for attempt in 1...2 {
            s.submit(recording: SyntheticSpeech.silence(2), sampleRate: 16000)
            XCTAssertEqual(s.state, .prompting(index: 0))
            XCTAssertEqual(s.lastReview?.problems, [.noSpeech])
            XCTAssertEqual(s.attempts[0], attempt)
            XCTAssertEqual(s.currentPrompt, first)
        }
        s.submit(recording: SyntheticSpeech.silence(2), sampleRate: 16000)
        XCTAssertEqual(s.currentPrompt, EnrollmentPrompts.alternates[0], "a stand-in of the same kind after three refusals")
        XCTAssertEqual(s.attempts[0], 0)
        s.submit(recording: phrase(), sampleRate: 16000)
        guard case .reviewing(0, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.accepted)
        s.acceptPhrase()
        XCTAssertNil(s.lastReview)
        XCTAssertEqual(s.acceptedCount, 1)
    }

    func testARecordedVoiceIsNotEnrolled() {
        let s = session(replay: alwaysReplay)
        s.submit(recording: phrase(), sampleRate: 16000)
        guard case .reviewing(0, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.problems.contains { if case .soundsReplayed = $0 { return true } else { return false } }, "\(review.problems)")
        let live = session(replay: neverReplay)
        live.submit(recording: phrase(), sampleRate: 16000)
        guard case .reviewing(0, let ok) = live.state else { return XCTFail("\(live.state)") }
        XCTAssertTrue(ok.accepted, "\(ok.problems)")
    }

    func testAPhraseFarLessLikeTheOthersThanUsualIsReadAgain() {
        var quality = EnrollmentQualityPolicy()
        quality.minimumAgreement = 0
        let s = EnrollmentSession(embedder: PitchEmbedder(), cohort: PitchEmbedder.cohort(avoiding: 120), store: MemoryTemplateStore(),
                                  prompts: Array(EnrollmentPrompts.standard.prefix(6)), quality: quality)
        for f0 in [120.0, 120.5, 121, 120.2] {
            s.submit(recording: phrase(f0), sampleRate: 16000)
            guard case .reviewing(_, let review) = s.state, review.accepted else { return XCTFail("\(s.state)") }
            s.acceptPhrase()
        }
        s.submit(recording: phrase(170), sampleRate: 16000)
        guard case .reviewing(4, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.problems.contains { if case .unlikeTheOthers = $0 { return true } else { return false } }, "\(review.problems)")
    }
}

final class PipelineLivenessTests: XCTestCase {
    final class Lips: LipActivityProviding {
        var opening: (Double) -> Double
        init(_ opening: @escaping (Double) -> Double) { self.opening = opening }
        func mouthOpening(from start: Double, to end: Double) -> [MouthSample]? {
            stride(from: start, through: end, by: 1.0 / 30).map { MouthSample(time: $0, opening: opening($0)) }
        }
    }

    private func say(_ words: String) -> SpokenClip { SpokenClip(f0: 120, words: words.split(separator: " ").map(String.init)) }

    func testTheExistingInitializerLeavesTheNewChecksOff() {
        let h = Harness()
        XCTAssertNil(h.pipeline.replayDetector)
        XCTAssertNil(h.pipeline.adaptation)
        XCTAssertNil(h.pipeline.lips)
    }

    func testAReplayedCommandIsRefusedWithoutAskingToRepeat() {
        let h = Harness()
        h.pipeline.replayDetector = alwaysReplay
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        XCTAssertEqual(h.rejections.last, .denied(.notOwner))
        XCTAssertTrue(h.speech.spoken.isEmpty)
        XCTAssertTrue(h.events.contains { if case .liveness(.suspectedReplay(.loudspeaker), _) = $0 { return true } else { return false } })
    }

    func testAFaceWhoseLipsDoNotMoveStopsTheCommand() {
        let h = Harness()
        h.pipeline.lips = Lips { 0.03 + 0.001 * sin($0 * 50) }
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [])
        XCTAssertTrue(h.events.contains { if case .liveness(.suspectedReplay(.lipsNotMoving), _) = $0 { return true } else { return false } })
    }

    func testALiveOwnerStillRunsAndTheTemplateLearns() {
        let h = Harness()
        h.pipeline.replayDetector = neverReplay
        h.pipeline.adaptation = .standard
        var saved: SpeakerTemplate?
        h.pipeline.onTemplateAdapted = { saved = $0 }
        h.play(say("jarvis pause the music"), after: 1)
        XCTAssertEqual(h.executor.performed, [.spoken(.playPause)])
        XCTAssertTrue(h.events.contains { if case .liveness(.live, _) = $0 { return true } else { return false } })
        XCTAssertNotNil(saved)
        XCTAssertNotNil(saved?.adaptation)
        XCTAssertTrue(h.events.contains { if case .templateAdapted = $0 { return true } else { return false } })
    }
}
