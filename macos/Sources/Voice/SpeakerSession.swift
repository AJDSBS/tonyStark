import Foundation

/// One utterance's voice print and how much it should count when several are averaged.
public struct SpeakerEvidence: Equatable, Sendable {
    public var embedding: [Float]
    public var weight: Double
    /// Pipeline clock time the utterance ended.
    public var time: Double

    public init(embedding: [Float], weight: Double, time: Double) {
        self.embedding = embedding; self.weight = weight; self.time = time
    }

    /// Longer and cleaner speech makes a steadier print: voiced seconds up to 2.5 s, times a
    /// factor rising from 0.25 at 5 dB SNR or less to 1 at 25 dB or more.
    public static func weight(of quality: SignalQuality) -> Double {
        let length = min(max(quality.voicedDuration, 0.1), 2.5)
        let clean = 0.25 + 0.75 * min(1, max(0, (quality.snrDB - 5) / 20))
        return length * clean
    }

    /// The weighted mean of the prints, normalised; the scoring of one print applies to it unchanged.
    public static func average(_ items: [SpeakerEvidence]) -> [Float]? {
        guard let first = items.first else { return nil }
        guard items.count > 1 else { return first.embedding }
        var sum = [Double](repeating: 0, count: first.embedding.count)
        for item in items {
            let v = Vector.normalized(item.embedding)
            for i in 0..<min(sum.count, v.count) { sum[i] += item.weight * Double(v[i]) }
        }
        return Vector.normalized(sum.map(Float.init))
    }
}

/// When the owner's voice print may learn from a command it accepted. Every condition must hold,
/// so a recording, a look-alike voice or a stream of borderline accepts cannot walk it away:
/// - the score clears the threshold by `minimumMargin`, and also clears it by
///   `minimumOriginalMargin` against the frozen enrollment print, and the frozen print scores it at
///   least as high as the `ownQuantile` of the owner's own enrollment phrases (leave-one-out), so
///   only commands that sound as much like the owner as their enrollment did are learned from;
/// - the face was present over the utterance and liveness found nothing (replay probability under
///   `maximumReplayProbability`, lips not out of step);
/// - at most `maximumPerDay` updates in any 24 hours;
/// - the enrollment centroid keeps at least `originalWeight` of the adapted centroid, one update
///   moves it by at most `maximumStep` (1 - cosine), and it never drifts more than `maximumDrift`
///   from the enrollment centroid;
/// - the threshold is recomputed for the adapted centroid but never set below the enrolled one.
/// Only embeddings are kept (`TemplateAdaptation.accepted`, at most `maximumStored`), never audio.
public struct TemplateAdaptationPolicy: Equatable, Sendable {
    public var enabled = true
    public var minimumMargin = 1.0
    public var minimumOriginalMargin = 0.5
    public var ownQuantile = 0.5
    public var maximumReplayProbability = 0.2
    public var maximumPerDay = 20
    public var maximumStored = 30
    public var originalWeight = 0.5
    public var maximumStep = 0.01
    public var maximumDrift = 0.05

    public init() {}

    public static let standard = TemplateAdaptationPolicy()
}

/// What adaptation has learned, stored inside the template. `original` is the enrollment print
/// exactly as enrolled; it never changes, so the adapted print can always be checked against it
/// or reset to it.
public struct TemplateAdaptation: Codable, Equatable, Sendable {
    public var originalCentroid: [Float]
    public var originalCohortMean: Double
    public var originalCohortDeviation: Double
    public var originalThreshold: Double
    /// Voice prints of accepted commands, newest last.
    public var accepted: [[Float]]
    /// When each update happened, newest last, for the daily cap.
    public var updates: [Date]

    public init(originalCentroid: [Float], originalCohortMean: Double, originalCohortDeviation: Double, originalThreshold: Double,
                accepted: [[Float]] = [], updates: [Date] = []) {
        self.originalCentroid = originalCentroid; self.originalCohortMean = originalCohortMean
        self.originalCohortDeviation = originalCohortDeviation; self.originalThreshold = originalThreshold
        self.accepted = accepted; self.updates = updates
    }
}

/// What the pipeline knew about an accepted command, for `TemplateAdapter`.
public struct AdaptationEvidence: Equatable, Sendable {
    public var facePresent: Bool
    public var liveness: LivenessDecision
    public var replayProbability: Double?

    public init(facePresent: Bool, liveness: LivenessDecision, replayProbability: Double?) {
        self.facePresent = facePresent; self.liveness = liveness; self.replayProbability = replayProbability
    }
}

public enum AdaptationOutcome: Equatable, Sendable {
    case updated(SpeakerTemplate)
    case skipped(String)
}

public enum TemplateAdapter {
    /// The enrollment template, frozen: the original centroid, its cohort statistics and threshold.
    public static func original(_ template: SpeakerTemplate) -> SpeakerTemplate {
        guard let a = template.adaptation else { return template }
        var t = template
        t.centroid = a.originalCentroid; t.cohortMean = a.originalCohortMean; t.cohortDeviation = a.originalCohortDeviation
        t.threshold = a.originalThreshold
        return t
    }

    /// Learns from `embedding`, a command just accepted as the owner, when `policy` allows it.
    public static func update(_ template: SpeakerTemplate, with embedding: [Float], evidence: AdaptationEvidence, cohort: [[Float]],
                              policy: TemplateAdaptationPolicy = .standard, calibration: CalibrationPolicy = .standard,
                              now: Date = Date()) -> AdaptationOutcome {
        guard policy.enabled else { return .skipped("adaptation is off") }
        guard evidence.facePresent else { return .skipped("no face over the utterance") }
        guard evidence.liveness != .notChecked || evidence.replayProbability != nil else { return .skipped("liveness not measured") }
        if case .suspectedReplay = evidence.liveness { return .skipped("liveness suspected a replay") }
        guard (evidence.replayProbability ?? 1) < policy.maximumReplayProbability else { return .skipped("replay probability too high") }
        let verifier = SpeakerVerifier(template: template, cohort: cohort, topK: calibration.topK)
        guard verifier.score(embedding) >= template.threshold + policy.minimumMargin else { return .skipped("score not far enough above the threshold") }
        let frozen = original(template)
        let anchor = SpeakerVerifier(template: frozen, cohort: cohort, topK: calibration.topK)
        let anchored = anchor.score(embedding)
        guard anchored >= frozen.threshold + policy.minimumOriginalMargin else { return .skipped("not close enough to the enrollment voice print") }
        let own = template.calibration.genuineScores
        guard own.isEmpty || anchored >= Vector.quantile(own, policy.ownQuantile) else {
            return .skipped("less like the owner than their own enrollment phrases")
        }
        var adaptation = template.adaptation ?? TemplateAdaptation(
            originalCentroid: template.centroid, originalCohortMean: template.cohortMean,
            originalCohortDeviation: template.cohortDeviation, originalThreshold: template.threshold)
        let recent = adaptation.updates.filter { now.timeIntervalSince($0) < 24 * 3600 }
        guard recent.count < policy.maximumPerDay else { return .skipped("daily update limit reached") }
        adaptation.accepted = Array((adaptation.accepted + [Vector.normalized(embedding)]).suffix(policy.maximumStored))
        adaptation.updates = recent + [now]
        let learned = Vector.normalized(Vector.mean(adaptation.accepted))
        let original = adaptation.originalCentroid
        let goal = Vector.normalized(zip(original, learned).map { Float(policy.originalWeight) * $0 + Float(1 - policy.originalWeight) * $1 })
        var low = 0.0, high = 1.0
        func blend(_ t: Double) -> [Float] {
            Vector.normalized(zip(template.centroid, goal).map { Float(1 - t) * $0 + Float(t) * $1 })
        }
        func allowed(_ c: [Float]) -> Bool {
            1 - Vector.dot(c, template.centroid) <= policy.maximumStep + 1e-9 && 1 - Vector.dot(c, original) <= policy.maximumDrift + 1e-9
        }
        if allowed(blend(1)) { low = 1 } else {
            for _ in 0..<30 { let mid = (low + high) / 2; if allowed(blend(mid)) { low = mid } else { high = mid } }
        }
        var updated = template
        updated.centroid = blend(low)
        updated.adaptation = adaptation
        let side = ThresholdCalibration.topStatistics(updated.centroid, cohort: cohort, k: calibration.topK)
        updated.cohortMean = side.mean; updated.cohortDeviation = side.deviation
        let recomputed = ThresholdCalibration.threshold(centroid: updated.centroid, cohort: cohort, policy: calibration, template: updated)
        updated.threshold = max(adaptation.originalThreshold, recomputed.threshold)
        return .updated(updated)
    }
}
