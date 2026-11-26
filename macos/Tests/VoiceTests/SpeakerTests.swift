import XCTest
import Perception
@testable import Voice
import VoiceSimulation

final class SpeakerTests: XCTestCase {
    let cohort = PitchEmbedder.cohort(avoiding: 120)
    let enrollment = (0..<6).map { PitchEmbedder.bump(120 * (1 + 0.01 * Double($0))) }

    func testThresholdSeparatesOwnerFromCohortWithASNorm() throws {
        let template = try ThresholdCalibration.calibrate(modelID: "test", enrollment: enrollment, cohort: cohort, now: Date(timeIntervalSince1970: 0))
        let verifier = SpeakerVerifier(template: template, cohort: cohort)
        XCTAssertGreaterThanOrEqual(verifier.score(PitchEmbedder.bump(121)), template.threshold)
        XCTAssertLessThan(verifier.score(PitchEmbedder.bump(200)), template.threshold)
        XCTAssertEqual(template.calibration.enrollmentRejectRate, 0)
        XCTAssertGreaterThanOrEqual(template.threshold, template.calibration.cohortQuantileScore)
        XCTAssertTrue(template.calibration.rule.contains("mean + 2.9 sd"))
        var quantile = CalibrationPolicy()
        quantile.rule = .cohortQuantile(0.995)
        let strict = try ThresholdCalibration.calibrate(modelID: "test", enrollment: enrollment, cohort: cohort, policy: quantile)
        XCTAssertTrue(strict.calibration.rule.contains("q0.995"))
    }

    func testCalibrationRefusesWeakInputsInsteadOfLoweringTheBar() {
        XCTAssertThrowsError(try ThresholdCalibration.calibrate(modelID: "t", enrollment: Array(enrollment.prefix(2)), cohort: cohort)) {
            XCTAssertEqual($0 as? CalibrationError, .tooFewEmbeddings(2))
        }
        XCTAssertThrowsError(try ThresholdCalibration.calibrate(modelID: "t", enrollment: enrollment, cohort: Array(cohort.prefix(10)))) {
            XCTAssertEqual($0 as? CalibrationError, .cohortTooSmall(10))
        }
        let scattered = [60.0, 95, 150, 240, 380].map { PitchEmbedder.bump($0) }
        XCTAssertThrowsError(try ThresholdCalibration.calibrate(modelID: "t", enrollment: scattered, cohort: cohort)) {
            guard case .poorSeparation = $0 as? CalibrationError else { return XCTFail("\($0)") }
        }
        XCTAssertNoThrow(try ThresholdCalibration.calibrate(modelID: "t", enrollment: scattered, cohort: cohort, enforceSeparation: false))
    }

    func testTemplatesRoundTripThroughFileStore() throws {
        let template = try ThresholdCalibration.calibrate(modelID: "test", enrollment: enrollment, cohort: cohort, now: Date(timeIntervalSince1970: 0))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("template-\(UUID().uuidString).json")
        let store = FileTemplateStore(url: url)
        XCTAssertNil(try store.load())
        try store.save(template)
        XCTAssertEqual(try store.load(), template)
        try store.delete()
        XCTAssertNil(try store.load())
        XCTAssertEqual(try TemplateCoding.decode(TemplateCoding.encode(template)), template)
    }

    func testReferenceEmbedderTellsDifferentPitchesApart() {
        let embedder = ReferenceSpeakerEmbedder()
        let a = SyntheticSpeech.voice(f0: 110, duration: 1.5)
        let b = SyntheticSpeech.voice(f0: 110, duration: 1.5, seed: 5)
        let c = SyntheticSpeech.voice(f0: 230, formants: (800, 2200), duration: 1.5)
        guard let ea = embedder.embed(a, sampleRate: 16000), let eb = embedder.embed(b, sampleRate: 16000),
              let ec = embedder.embed(c, sampleRate: 16000) else { return XCTFail("no embedding") }
        XCTAssertEqual(ea.count, embedder.dimension)
        XCTAssertGreaterThan(Vector.dot(ea, eb), Vector.dot(ea, ec))
    }
}

final class EnrollmentTests: XCTestCase {
    private func session(store: MemoryTemplateStore = MemoryTemplateStore(), prompts: Int = 4) -> EnrollmentSession {
        EnrollmentSession(embedder: PitchEmbedder(), cohort: PitchEmbedder.cohort(avoiding: 120), store: store,
                          prompts: Array(EnrollmentPrompts.standard.prefix(prompts)))
    }

    private func phrase(_ f0: Double = 120, level: Double = 0.1, noise: Double = 0.0005) -> [Float] {
        SyntheticSpeech.silence(0.4, noise: noise) + SyntheticSpeech.voice(f0: f0, duration: 2, level: level) + SyntheticSpeech.silence(0.4, noise: noise, seed: 3)
    }

    func testCleanPhrasesProduceASavedTemplate() {
        let store = MemoryTemplateStore()
        let s = session(store: store)
        var changes = 0
        s.onChange = { changes += 1 }
        for i in 0..<4 {
            XCTAssertEqual(s.currentPrompt, EnrollmentPrompts.standard[i])
            s.submit(recording: phrase(120 * (1 + 0.005 * Double(i))), sampleRate: 16000)
            guard case .reviewing(_, let review) = s.state else { return XCTFail("\(s.state)") }
            XCTAssertTrue(review.accepted, "\(review.problems)")
            s.acceptPhrase()
        }
        XCTAssertEqual(s.state, .finished)
        XCTAssertNotNil(store.template)
        XCTAssertTrue(s.keptAudio.isEmpty, "audio is dropped unless the user opts in")
        XCTAssertEqual(changes, 8)
    }

    func testBadRecordingsAreExplainedAndRedone() {
        let s = session()
        s.submit(recording: SyntheticSpeech.silence(2), sampleRate: 16000)
        guard case .reviewing(0, let silent) = s.state else { return XCTFail() }
        XCTAssertEqual(silent.problems, [.noSpeech])
        XCTAssertTrue(silent.advice.contains("microphone"))
        s.acceptPhrase()
        XCTAssertEqual(s.state, .prompting(index: 0), "a rejected phrase cannot be accepted")
        s.submit(recording: zip(phrase(level: 0.4), SyntheticSpeech.silence(2.8, noise: 0.03, seed: 8)).map(+), sampleRate: 16000)
        guard case .reviewing(0, let noisy) = s.state else { return XCTFail() }
        XCTAssertTrue(noisy.problems.contains { if case .tooNoisy = $0 { return true } else { return false } }, "\(noisy)")
        s.redoPhrase()
        s.submit(recording: phrase(level: 3).map { max(-1, min(1, $0)) }, sampleRate: 16000)
        guard case .reviewing(0, let clipped) = s.state else { return XCTFail() }
        XCTAssertTrue(clipped.problems.contains(.clipped))
        XCTAssertEqual(s.acceptedCount, 0)
    }

    func testADifferentVoiceMidwayIsCaught() {
        let s = session()
        for _ in 0..<2 { s.submit(recording: phrase(), sampleRate: 16000); s.acceptPhrase() }
        s.submit(recording: phrase(260), sampleRate: 16000)
        guard case .reviewing(2, let review) = s.state else { return XCTFail("\(s.state)") }
        XCTAssertTrue(review.problems.contains { if case .differentVoice = $0 { return true } else { return false } })
    }

    func testCancelForgetsEverything() {
        let store = MemoryTemplateStore()
        let s = session(store: store)
        s.submit(recording: phrase(), sampleRate: 16000); s.acceptPhrase()
        s.cancel()
        XCTAssertEqual(s.acceptedCount, 0)
        XCTAssertNil(store.template)
        XCTAssertNil(s.currentPrompt)
    }
}

final class PolicyTests: XCTestCase {
    final class Readings: FacePresenceProviding {
        var gap: ClosedRange<Double>?
        func presence(at time: Double) -> FacePresence {
            if let gap, gap.contains(time) { return .absent(at: time) }
            return FacePresence(present: true, confidence: 0.9, timestamp: time - 0.03)
        }
    }

    func testPresenceMustHoldAcrossTheWholeUtterance() {
        let face = Readings()
        let policy = PresencePolicy()
        XCTAssertEqual(PresenceCheck.evaluate(policy, provider: face, camera: .running, start: 1, end: 3, now: 3.5, tier: .standard), .present)
        face.gap = 1.9...2.1
        guard case .absent = PresenceCheck.evaluate(policy, provider: face, camera: .running, start: 1, end: 3, now: 3.5, tier: .standard) else {
            return XCTFail("looking away mid-command must fail")
        }
        XCTAssertEqual(PresenceCheck.evaluate(policy, provider: face, camera: .unavailable, start: 1, end: 3, now: 3.5, tier: .safe), .cameraUnavailable)
        XCTAssertEqual(PresenceCheck.evaluate(policy, provider: NoFacePresence(), camera: .running, start: 1, end: 3, now: 3.5, tier: .safe), .absent(at: 0.75))
    }

    func testCameraOffOptionCoversSafeCommandsOnly() {
        let policy = PresencePolicy(mode: .voiceOnlyWhenCameraOff)
        XCTAssertEqual(PresenceCheck.evaluate(policy, provider: nil, camera: .unavailable, start: 0, end: 1, now: 1, tier: .safe), .notRequired)
        XCTAssertEqual(PresenceCheck.evaluate(policy, provider: nil, camera: .unavailable, start: 0, end: 1, now: 1, tier: .standard), .cameraUnavailable)
    }

    func testStaleOrUnsureReadingsDoNotCount() {
        final class Stale: FacePresenceProviding {
            let offset: Double, confidence: Double
            init(offset: Double, confidence: Double) { self.offset = offset; self.confidence = confidence }
            func presence(at time: Double) -> FacePresence { FacePresence(present: true, confidence: confidence, timestamp: time - offset) }
        }
        let policy = PresencePolicy()
        for provider in [Stale(offset: 2, confidence: 0.9), Stale(offset: 0.01, confidence: 0.3), Stale(offset: -0.5, confidence: 0.9)] {
            guard case .absent = PresenceCheck.evaluate(policy, provider: provider, camera: .running, start: 0, end: 1, now: 1.3, tier: .safe) else {
                return XCTFail("\(provider.offset) \(provider.confidence)")
            }
        }
    }

    func testAuthorizerRules() {
        let a = CommandAuthorizer(guest: GuestPolicy(maximumTier: .risky))
        let session = GuestSession(started: 0, duration: 600, policy: a.guest)
        XCTAssertEqual(a.authorize(tier: .risky, speaker: .owner(score: 5), guestSession: nil, presence: .present, now: 1), .allowed(needsConfirmation: true))
        XCTAssertEqual(a.authorize(tier: .safe, speaker: .owner(score: 5), guestSession: nil, presence: .absent(at: 1), now: 1), .denied(.noFace))
        XCTAssertEqual(a.authorize(tier: .safe, speaker: .unknown(score: 0), guestSession: nil, presence: .present, now: 1), .denied(.notOwner))
        XCTAssertEqual(a.authorize(tier: .standard, speaker: .guest(score: 0), guestSession: session, presence: .present, now: 1), .allowed(needsConfirmation: false))
        XCTAssertEqual(a.authorize(tier: .risky, speaker: .guest(score: 0), guestSession: session, presence: .present, now: 1), .denied(.guestNotPermitted(.risky)),
                       "guests never get risky commands, whatever the policy says")
        XCTAssertEqual(a.authorize(tier: .safe, speaker: .guest(score: 0), guestSession: session, presence: .present, now: 601), .denied(.notOwner))
        XCTAssertEqual(a.authorizeMeta(speaker: .guest(score: 0), presence: .present), .denied(.ownerOnly))
        XCTAssertEqual(GuestSession(started: 0, duration: 1e9, policy: GuestPolicy()).expires, 4 * 3600)
    }
}
