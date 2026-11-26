import Foundation

/// Turns speech into a fixed-length voice print. Implementations are tied to one model, so a
/// template made with one embedder is never scored against another's output.
public protocol SpeakerEmbedder: AnyObject {
    /// Names the model and its version; stored in templates.
    var modelID: String { get }
    var dimension: Int { get }
    /// An L2-normalised embedding of 16 kHz mono speech, or nil when there is too little speech.
    func embed(_ samples: [Float], sampleRate: Double) -> [Float]?
}

public enum Vector {
    public static func dot(_ a: [Float], _ b: [Float]) -> Double {
        var sum: Double = 0
        for i in 0..<min(a.count, b.count) { sum += Double(a[i]) * Double(b[i]) }
        return sum
    }

    public static func normalized(_ v: [Float]) -> [Float] {
        let norm = sqrt(dot(v, v))
        return norm > 0 ? v.map { Float(Double($0) / norm) } : v
    }

    public static func mean(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        var sum = [Double](repeating: 0, count: first.count)
        for v in vectors { for i in 0..<min(sum.count, v.count) { sum[i] += Double(v[i]) } }
        return sum.map { Float($0 / Double(vectors.count)) }
    }

    public static func meanAndDeviation(_ values: [Double]) -> (mean: Double, deviation: Double) {
        guard !values.isEmpty else { return (0, 0) }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return (mean, sqrt(variance))
    }

    /// Nearest-rank quantile, so the value returned is one that occurred.
    public static func quantile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted[max(0, min(sorted.count - 1, Int((q * Double(sorted.count)).rounded(.up)) - 1))]
    }
}

/// A pure-Swift voice print from cepstral statistics: the mean and spread of 19 MFCCs and the
/// spread of their deltas over voiced frames, standardised per dimension. It needs no model
/// file, so tests and the Linux bench run it anywhere. It is far weaker than a neural
/// embedder (see Sources/Voice/README.md), and the app does not use it for the owner lock.
public final class ReferenceSpeakerEmbedder: SpeakerEmbedder {
    public let modelID: String
    public let dimension = 57
    private let features = SpeechFeatures(melBands: 40, cepstra: 20)
    /// Per-dimension mean and deviation of a background population; identity when nil.
    public private(set) var standardization: (mean: [Double], deviation: [Double])?

    public init(standardization: (mean: [Double], deviation: [Double])? = nil) {
        self.standardization = standardization
        modelID = "reference-cepstral-stats-v1"
    }

    /// Learns the per-dimension standardisation from background speech (never the owner's).
    public func fitStandardization(_ recordings: [[Float]], sampleRate: Double = 16000) {
        let raw = recordings.compactMap { statistics($0, sampleRate: sampleRate) }
        guard raw.count > 1 else { return }
        var mean = [Double](repeating: 0, count: dimension), deviation = mean
        for v in raw { for i in 0..<dimension { mean[i] += v[i] / Double(raw.count) } }
        for v in raw { for i in 0..<dimension { deviation[i] += (v[i] - mean[i]) * (v[i] - mean[i]) / Double(raw.count) } }
        standardization = (mean, deviation.map { max(sqrt($0), 1e-6) })
    }

    public func embed(_ samples: [Float], sampleRate: Double) -> [Float]? {
        guard var v = statistics(samples, sampleRate: sampleRate) else { return nil }
        if let standardization {
            for i in 0..<dimension { v[i] = (v[i] - standardization.mean[i]) / standardization.deviation[i] }
        }
        return Vector.normalized(v.map(Float.init))
    }

    private func statistics(_ samples: [Float], sampleRate: Double) -> [Double]? {
        let (logMel, energy) = features.logMel(samples)
        guard let peak = energy.max() else { return nil }
        let cepstra = features.cepstra(logMel)
        let keep = energy.indices.filter { energy[$0] > peak - Float(log(pow(10, 3.5))) }
        guard keep.count >= 30 else { return nil }
        let count = cepstra[0].count
        var mean = [Double](repeating: 0, count: count), square = mean, deltaSquare = mean
        for f in keep {
            let previous = cepstra[max(0, f - 2)], next = cepstra[min(cepstra.count - 1, f + 2)]
            for i in 0..<count {
                let c = Double(cepstra[f][i])
                mean[i] += c; square[i] += c * c
                let d = Double(next[i] - previous[i]) / 4
                deltaSquare[i] += d * d
            }
        }
        let n = Double(keep.count)
        let mu = mean.map { $0 / n }
        let sd = (0..<count).map { sqrt(max(0, square[$0] / n - mu[$0] * mu[$0])) }
        return mu + sd + deltaSquare.map { sqrt($0 / n) }
    }
}

/// Two or more speaker models as one: each part's L2-normalised voice print, concatenated and
/// scaled by 1/sqrt(n), so a cosine between two fused prints is the mean of the parts' cosines and
/// the scoring, calibration and template code need nothing new. The model ID joins the parts' IDs
/// with "+", so a template made with ECAPA alone is never scored against the fused print.
/// scripts/voice/eval-ecapa.py --model fused computes exactly this for the bench.
public final class ConcatenatedSpeakerEmbedder: SpeakerEmbedder {
    public let parts: [SpeakerEmbedder]
    public let modelID: String
    public let dimension: Int

    public init(_ parts: [SpeakerEmbedder]) {
        self.parts = parts
        modelID = parts.map(\.modelID).joined(separator: "+")
        dimension = parts.reduce(0) { $0 + $1.dimension }
    }

    public func embed(_ samples: [Float], sampleRate: Double) -> [Float]? {
        var out: [Float] = []
        out.reserveCapacity(dimension)
        for part in parts {
            guard let print = part.embed(samples, sampleRate: sampleRate), print.count == part.dimension else { return nil }
            out += Vector.normalized(print)
        }
        return Vector.normalized(out)
    }

    /// The fused print of voice prints the parts already made, in the parts' order.
    public static func fuse(_ prints: [[Float]]) -> [Float] {
        Vector.normalized(prints.flatMap(Vector.normalized))
    }
}

/// How a test embedding is scored against the enrolled voice.
public enum ScoringMethod: String, Codable, Sendable {
    /// Cosine similarity to the mean of the enrollment embeddings.
    case cosine
    /// Adaptive symmetric normalisation: the cosine, standardised against the most similar
    /// cohort voices on both the template's side and the test's side.
    case asNorm
}

/// The enrolled owner: embeddings, the threshold calibrated for them, and how it was chosen.
/// Templates stay on the device (Keychain in the app); the audio they came from is not kept.
public struct SpeakerTemplate: Codable, Equatable, Sendable {
    public var modelID: String
    public var embeddings: [[Float]]
    public var centroid: [Float]
    public var scoring: ScoringMethod
    public var threshold: Double
    /// Mean and deviation of the top cohort scores against the centroid, for AS-norm.
    public var cohortMean: Double
    public var cohortDeviation: Double
    public var calibration: CalibrationReport
    public var created: Date
    /// What the template learned from accepted commands since enrollment, with the frozen enrollment
    /// print; nil until the first update (and in templates saved before adaptation existed).
    public var adaptation: TemplateAdaptation?

    public init(modelID: String, embeddings: [[Float]], centroid: [Float], scoring: ScoringMethod, threshold: Double,
                cohortMean: Double, cohortDeviation: Double, calibration: CalibrationReport, created: Date,
                adaptation: TemplateAdaptation? = nil) {
        self.modelID = modelID; self.embeddings = embeddings; self.centroid = centroid; self.scoring = scoring
        self.threshold = threshold; self.cohortMean = cohortMean; self.cohortDeviation = cohortDeviation
        self.calibration = calibration; self.created = created; self.adaptation = adaptation
    }
}

/// What the calibration saw, kept with the template so the threshold can be explained.
public struct CalibrationReport: Codable, Equatable, Sendable {
    /// Leave-one-out scores of each enrollment phrase against the others.
    public var genuineScores: [Double]
    /// Cohort (other speakers) scores against the template, summarised.
    public var cohortCount: Int
    public var cohortQuantileScore: Double
    public var cohortMaxScore: Double
    /// The rule that produced the threshold, in words.
    public var rule: String
    /// Share of the owner's own enrollment phrases the threshold would reject.
    public var enrollmentRejectRate: Double

    public init(genuineScores: [Double], cohortCount: Int, cohortQuantileScore: Double, cohortMaxScore: Double,
                rule: String, enrollmentRejectRate: Double) {
        self.genuineScores = genuineScores; self.cohortCount = cohortCount; self.cohortQuantileScore = cohortQuantileScore
        self.cohortMaxScore = cohortMaxScore; self.rule = rule; self.enrollmentRejectRate = enrollmentRejectRate
    }
}

/// How the threshold is read off the cohort's scores against a new template.
public enum ThresholdRule: Equatable, Sendable {
    /// The `q` quantile of the cohort scores. With a cohort of a few hundred, a high quantile is
    /// close to the single highest score, so it swings with one unlucky voice.
    case cohortQuantile(Double)
    /// The cohort mean plus `z` standard deviations: a Gaussian tail estimate that uses every
    /// cohort score, so it is steadier per owner.
    case gaussianTail(z: Double)
}

public struct CalibrationPolicy: Equatable, Sendable {
    public var scoring: ScoringMethod = .asNorm
    /// z 2.9 was chosen on the development seeds (0, 4, 5) as the lowest that kept their pooled
    /// impostor accept rate at or under 0.5%, half the 1% target, with the shipped cohort.
    public var rule = ThresholdRule.gaussianTail(z: 2.9)
    /// Added to the rule's threshold, in score units (cosine for .cosine, standard deviations for .asNorm).
    public var margin = 0.0
    /// Cohort voices whose scores define AS-norm statistics.
    public var topK = 40
    /// Enrollment fails when the threshold would reject more of the owner's own phrases than this.
    public var maximumEnrollmentRejectRate = 0.3

    public init() {}

    public static let standard = CalibrationPolicy()
}

public enum CalibrationError: Error, Equatable {
    case tooFewEmbeddings(Int)
    case cohortTooSmall(Int)
    case modelMismatch
    /// The owner's own phrases score below the threshold too often: the voice is too close to the cohort in this setting.
    case poorSeparation(enrollmentRejectRate: Double)
}

/// Builds a template and its threshold from the enrollment embeddings and a cohort of other voices.
///
/// The rule: score every cohort embedding against the new template (with the chosen method),
/// set the threshold from those scores by `CalibrationPolicy.rule` plus `margin`, then check the
/// owner's own phrases with leave-one-out scoring. The threshold is never lowered to suit the
/// owner; if too many of their phrases fall below it, enrollment fails with `poorSeparation`
/// and asks for a quieter room, rather than accepting a weaker lock.
public enum ThresholdCalibration {
    /// `enforceSeparation: false` returns the template even when it would fail `poorSeparation`, for measurement only.
    public static func calibrate(modelID: String, enrollment: [[Float]], cohort: [[Float]],
                                 policy: CalibrationPolicy = .standard, now: Date = Date(), enforceSeparation: Bool = true) throws -> SpeakerTemplate {
        guard enrollment.count >= 3 else { throw CalibrationError.tooFewEmbeddings(enrollment.count) }
        guard cohort.count >= max(20, policy.topK + 1) else { throw CalibrationError.cohortTooSmall(cohort.count) }
        let centroid = Vector.normalized(Vector.mean(enrollment))
        let side = topStatistics(centroid, cohort: cohort, k: policy.topK)
        var template = SpeakerTemplate(modelID: modelID, embeddings: enrollment, centroid: centroid, scoring: policy.scoring,
                                       threshold: 0, cohortMean: side.mean, cohortDeviation: side.deviation,
                                       calibration: CalibrationReport(genuineScores: [], cohortCount: cohort.count, cohortQuantileScore: 0,
                                                                      cohortMaxScore: 0, rule: "", enrollmentRejectRate: 0),
                                       created: now)
        let tail = threshold(centroid: centroid, cohort: cohort, policy: policy, template: template)
        let quantile = tail.quantile, ruleText = tail.rule, impostor = tail.impostor
        template.threshold = tail.threshold
        let genuine = enrollment.indices.map { i -> Double in
            var rest = enrollment
            rest.remove(at: i)
            var held = template
            held.centroid = Vector.normalized(Vector.mean(rest))
            let s = topStatistics(held.centroid, cohort: cohort, k: policy.topK)
            held.cohortMean = s.mean; held.cohortDeviation = s.deviation
            return SpeakerVerifier(template: held, cohort: cohort, topK: policy.topK).score(enrollment[i])
        }
        let rejectRate = Double(genuine.filter { $0 < template.threshold }.count) / Double(genuine.count)
        template.calibration = CalibrationReport(
            genuineScores: genuine, cohortCount: cohort.count, cohortQuantileScore: quantile, cohortMaxScore: impostor.max() ?? 0,
            rule: "threshold = \(ruleText) (\(policy.scoring.rawValue)) + \(policy.margin)",
            enrollmentRejectRate: rejectRate)
        if enforceSeparation, rejectRate > policy.maximumEnrollmentRejectRate { throw CalibrationError.poorSeparation(enrollmentRejectRate: rejectRate) }
        return template
    }

    /// The threshold `policy` sets for a template centred on `centroid`: each cohort voice is scored
    /// against it with that voice left out of the cohort, then the rule is applied to those scores.
    static func threshold(centroid: [Float], cohort: [[Float]], policy: CalibrationPolicy, template: SpeakerTemplate)
        -> (threshold: Double, quantile: Double, rule: String, impostor: [Double]) {
        let impostor = cohort.indices.map { i -> Double in
            var others = cohort
            others.remove(at: i)
            var held = template
            held.centroid = centroid
            let s = topStatistics(centroid, cohort: others, k: policy.topK)
            held.cohortMean = s.mean; held.cohortDeviation = s.deviation
            return SpeakerVerifier(template: held, cohort: others, topK: policy.topK).score(cohort[i])
        }
        let quantile: Double
        let ruleText: String
        switch policy.rule {
        case .cohortQuantile(let q):
            quantile = Vector.quantile(impostor, q)
            ruleText = "q\(q) of \(cohort.count) cohort scores"
        case .gaussianTail(let z):
            let stats = Vector.meanAndDeviation(impostor)
            quantile = stats.mean + z * stats.deviation
            ruleText = "mean + \(z) sd of \(cohort.count) cohort scores"
        }
        return (quantile + policy.margin, quantile, ruleText, impostor)
    }

    static func topStatistics(_ embedding: [Float], cohort: [[Float]], k: Int) -> (mean: Double, deviation: Double) {
        let scores = cohort.map { Vector.dot(embedding, $0) }.sorted(by: >).prefix(max(1, k))
        let stats = Vector.meanAndDeviation(Array(scores))
        return (stats.mean, max(stats.deviation, 1e-3))
    }
}

public struct SpeakerDecision: Equatable, Sendable {
    public var score: Double
    public var threshold: Double
    public var accepted: Bool { score >= threshold }
}

/// Scores embeddings against the owner's template.
public struct SpeakerVerifier {
    public let template: SpeakerTemplate
    public let cohort: [[Float]]
    public let topK: Int

    public init(template: SpeakerTemplate, cohort: [[Float]], topK: Int = CalibrationPolicy.standard.topK) {
        self.template = template; self.cohort = cohort; self.topK = topK
    }

    public func score(_ embedding: [Float]) -> Double {
        let cosine = Vector.dot(template.centroid, embedding)
        switch template.scoring {
        case .cosine:
            return cosine
        case .asNorm:
            let test = ThresholdCalibration.topStatistics(embedding, cohort: cohort, k: topK)
            return 0.5 * ((cosine - template.cohortMean) / template.cohortDeviation + (cosine - test.mean) / test.deviation)
        }
    }

    public func verify(_ embedding: [Float]) -> SpeakerDecision {
        SpeakerDecision(score: score(embedding), threshold: template.threshold)
    }
}
