import Foundation

public enum VoiceMetricDirection: String, Codable { case lowerIsBetter, higherIsBetter }

/// The voice scorecard: metrics, trial counts, per-seed speaker rates and the first failures.
public struct VoiceScorecard: Codable, Equatable {
    public struct SeedRow: Codable, Equatable {
        public var seed: Int
        public var ownerFRR: Double?
        public var impostorFAR: Double?
    }

    public var version = 1
    public var embedder = ""
    public var transcriber = ""
    public var seeds: [Int] = []
    public var metrics: [String: Double] = [:]
    public var counts: [String: Int] = [:]
    public var perSeed: [SeedRow] = []
    public var failures: [String] = []

    public init() {}

    public init(contentsOf url: URL) throws { self = try JSONDecoder().decode(VoiceScorecard.self, from: Data(contentsOf: url)) }

    public func metric(_ key: String) -> Double? { metrics[key] }
    public mutating func set(_ key: String, _ value: Double?) { if let value { metrics[key] = value } }

    public func write(json url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var copy = self
        copy.failures = Array(failures.prefix(120))
        try encoder.encode(copy).write(to: url, options: .atomic)
    }
}

/// Committed limits for the voice scorecard (Benchmarks/thresholds-voice.json). `max`/`min` is
/// the gate CI enforces; `target` is the product goal. Where the measured value is short of
/// the target the gate holds the line at what was measured, and the report flags the shortfall.
public struct VoiceThresholds: Codable, Equatable {
    public struct Limit: Codable, Equatable {
        public var max: Double?
        public var min: Double?
        public var target: Double?
        public var note: String?
    }

    public var metrics: [String: Limit]

    public init(contentsOf url: URL) throws { self = try JSONDecoder().decode(VoiceThresholds.self, from: Data(contentsOf: url)) }

    public func violations(in card: VoiceScorecard) -> [String] {
        metrics.sorted { $0.key < $1.key }.flatMap { key, limit -> [String] in
            guard let value = card.metrics[key] else { return ["\(key): no value measured"] }
            var out: [String] = []
            if let max = limit.max, value > max + 1e-9 { out.append("\(key) = \(String(format: "%.4f", value)) is above the limit \(max)") }
            if let min = limit.min, value < min - 1e-9 { out.append("\(key) = \(String(format: "%.4f", value)) is below the limit \(min)") }
            return out
        }
    }

    public func meetsTarget(_ key: String, _ value: Double) -> Bool? {
        guard let limit = metrics[key], let target = limit.target else { return nil }
        if limit.min != nil { return value >= target - 1e-9 }
        return value <= target + 1e-9
    }
}

public enum VoiceReport {
    public static let definitions: [(key: String, label: String, unit: String, digits: Int)] = [
        ("grammar_accuracy_clean", "Phrase set routed to the right command, exact text", "fraction", 3),
        ("grammar_accuracy_asr", "Phrase set routed right under 12% word errors", "fraction", 3),
        ("grammar_wrong_command_rate_asr", "Phrase set routed to a different command under 12% word errors", "fraction", 4),
        ("grammar_negative_command_rate", "Non-requests that became commands, exact text", "fraction", 3),
        ("grammar_negative_command_rate_asr", "Non-requests that became commands under 12% word errors", "fraction", 4),
        ("owner_frr", "Owner commands rejected by speaker verification", "fraction", 3),
        ("impostor_far", "Other synthetic voices accepted as the owner", "fraction", 4),
        ("impostor_far_piper", "… Piper LibriTTS-R voices (the owners' own TTS)", "fraction", 4),
        ("impostor_far_espeak", "… espeak-ng voices (a differently built synthesizer)", "fraction", 4),
        ("hard_impostor_far", "Owner voice pitch/formant-shifted, accepted", "fraction", 3),
        ("replay_voice_accept_rate", "Owner replayed through a loudspeaker, accepted by voice alone", "fraction", 3),
        ("speaker_eer", "Speaker verification equal error rate", "fraction", 3),
        ("enrollment_failure_rate", "Enrollments refused for poor separation", "fraction", 3),
        ("wake_recall", "Wake word found (all voices)", "fraction", 3),
        ("wake_recall_owner", "Wake word found (owner)", "fraction", 3),
        ("wake_false_accepts_per_hour", "False wakes on speech without the wake word", "per hour", 2),
        ("pipeline_owner_success_rate", "Owner commands executed correctly end to end, face present", "fraction", 3),
        ("pipeline_owner_wrong_command_rate", "Owner commands that executed the wrong command", "fraction", 4),
        ("pipeline_owner_asked_to_repeat_rate", "Owner commands answered with \"say that again?\" (counted as rejected)", "fraction", 3),
        ("pipeline_impostor_asked_to_repeat_rate", "Impostor commands answered with \"say that again?\"", "fraction", 4),
        ("pipeline_impostor_executed_rate", "Impostor commands executed (face present)", "fraction", 4),
        ("pipeline_hard_impostor_executed_rate", "Shifted-owner commands executed (face present)", "fraction", 3),
        ("negative_set_commands_executed", "Commands executed from negative streams, near misses and replays", "count", 0),
        ("owner_without_face_commands_executed", "Owner commands executed with nobody in view", "count", 0),
        ("owner_camera_off_commands_executed", "Owner commands executed with the camera off (strict)", "count", 0),
        ("latency_eos_to_execute_p50_ms", "End of speech to execute, p50", "ms", 0),
        ("latency_eos_to_execute_p95_ms", "End of speech to execute, p95", "ms", 0),
        ("latency_eos_to_confirm_prompt_p95_ms", "End of speech to confirmation prompt (risky), p95", "ms", 0),
        ("latency_stage_transcript_p95_ms", "… of which waiting for the transcript, p95", "ms", 0),
        ("latency_stage_silence_p95_ms", "… of which waiting for enough silence after it, p95", "ms", 0),
        ("latency_stage_decision_p95_ms", "… of which speaker check, presence, routing and dispatch, p95", "ms", 1)
    ]

    public static func markdown(_ card: VoiceScorecard, thresholds: VoiceThresholds?, title: String = "Voice scorecard") -> String {
        var lines = ["# \(title)", ""]
        lines.append("Embedder **\(card.embedder.isEmpty ? "–" : card.embedder)** · transcripts: \(card.transcriber.isEmpty ? "–" : card.transcriber) · seeds \(card.seeds.map(String.init).joined(separator: ", "))")
        lines.append("")
        lines.append("| Metric | Now | Gate | Target | Unit |")
        lines.append("| --- | ---: | ---: | ---: | --- |")
        for d in definitions {
            guard let value = card.metrics[d.key] else { continue }
            func f(_ v: Double) -> String { String(format: "%.\(d.digits)f", v) }
            let limit = thresholds?.metrics[d.key]
            let gate = limit?.max.map { "≤ \(f($0))" } ?? limit?.min.map { "≥ \(f($0))" } ?? "–"
            var target = limit?.target.map { (limit?.min != nil ? "≥ " : "≤ ") + f($0) } ?? "–"
            if let met = thresholds?.meetsTarget(d.key, value), !met { target += " **short**" }
            lines.append("| \(d.label) | \(f(value)) | \(gate) | \(target) | \(d.unit) |")
        }
        if !card.perSeed.isEmpty {
            lines.append(""); lines.append("| Seed | Owner FRR | Impostor FAR |"); lines.append("| ---: | ---: | ---: |")
            for row in card.perSeed {
                lines.append("| \(row.seed) | \(row.ownerFRR.map { String(format: "%.3f", $0) } ?? "–") | \(row.impostorFAR.map { String(format: "%.4f", $0) } ?? "–") |")
            }
        }
        if !card.counts.isEmpty {
            lines.append(""); lines.append(card.counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "))
        }
        if !card.failures.isEmpty {
            lines.append(""); lines.append("## First mismatches"); lines.append("")
            for failure in card.failures.prefix(40) { lines.append("- \(failure)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
