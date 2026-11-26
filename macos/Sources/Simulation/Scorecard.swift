import Foundation
import Gestures
import Intent

public enum Direction: String, Codable {
    case lowerIsBetter, higherIsBetter
}

public struct MetricDefinition {
    public let key: String
    public let label: String
    public let unit: String
    public let direction: Direction
    public let digits: Int
}

/// The numbers the bench reports, in the order they appear in the summary.
public enum ScorecardMetrics {
    public static let all: [MetricDefinition] = [
        .init(key: "latency_p50_ms", label: "Motion-to-cursor latency p50", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "latency_p95_ms", label: "Motion-to-cursor latency p95", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "jitter_rms_px_mean", label: "Still-hand cursor jitter, mean", unit: "px RMS", direction: .lowerIsBetter, digits: 2),
        .init(key: "jitter_rms_px_p95", label: "Still-hand cursor jitter, p95", unit: "px RMS", direction: .lowerIsBetter, digits: 2),
        .init(key: "flick_overshoot_px_p95", label: "Fast-flick overshoot p95", unit: "px", direction: .lowerIsBetter, digits: 1),
        .init(key: "flick_overshoot_pct_p95", label: "Fast-flick overshoot p95", unit: "% of travel", direction: .lowerIsBetter, digits: 1),
        .init(key: "flick_lag_ms_p50", label: "Fast-flick lag p50", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "flick_lag_ms_p95", label: "Fast-flick lag p95", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "settle_ms_p50", label: "Settle time p50 (within 8 px)", unit: "ms", direction: .lowerIsBetter, digits: 0),
        .init(key: "settle_ms_p95", label: "Settle time p95 (within 8 px)", unit: "ms", direction: .lowerIsBetter, digits: 0),
        .init(key: "click_hit_rate", label: "Clicks that land within 12 px of a small target", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "click_error_px_mean", label: "Click error, mean", unit: "px", direction: .lowerIsBetter, digits: 2),
        .init(key: "click_error_px_p95", label: "Click error, p95", unit: "px", direction: .lowerIsBetter, digits: 2),
        .init(key: "misfire_stream_rate", label: "Negative streams with any command", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "misfires_per_minute", label: "Commands on negative streams", unit: "per minute", direction: .lowerIsBetter, digits: 2),
        .init(key: "missed_gesture_rate", label: "Gesture runs missing an expected command", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "spurious_command_rate", label: "Gesture runs with extra commands", unit: "fraction", direction: .lowerIsBetter, digits: 3)
    ]
}

public struct ScenarioSummary: Codable, Equatable {
    public var name: String
    public var kind: ScenarioKind
    public var runs: Int
    /// Runs whose command sequence matched exactly (positive) or that produced no command (negative).
    public var exact: Int
    public var missed: Int
    public var extra: Int
}

/// The same metrics for one slice of the simulated population, such as everyone on a TV or everyone with a tremor.
public struct SegmentSummary: Codable, Equatable {
    public var axis: String
    public var value: String
    public var users: Int
    public var metrics: [String: Double]
}

public struct Scorecard: Codable, Equatable {
    public var version = 1
    public var mode: String
    public var seedsPerProfile: Int
    public var profiles: [String]
    public var display: String
    public var runs: Int
    public var metrics: [String: Double]
    public var scenarios: [ScenarioSummary]
    /// The first runs whose command sequence differed from the expectation, for debugging.
    public var failures: [String]
    /// Present on the universal card.
    public var segments: [SegmentSummary]?

    public func write(json url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public init(contentsOf url: URL) throws { self = try JSONDecoder().decode(Scorecard.self, from: Data(contentsOf: url)) }

    public init(mode: String, seedsPerProfile: Int, profiles: [String], display: String, runs: Int,
                metrics: [String: Double], scenarios: [ScenarioSummary], failures: [String], segments: [SegmentSummary]? = nil) {
        self.mode = mode; self.seedsPerProfile = seedsPerProfile; self.profiles = profiles; self.display = display
        self.runs = runs; self.metrics = metrics; self.scenarios = scenarios; self.failures = failures; self.segments = segments
    }
}

/// Limits a scorecard must stay inside. Committed in Benchmarks/thresholds.json; a metric
/// without a limit is reported but not enforced.
public struct Thresholds: Codable, Equatable {
    public struct Limit: Codable, Equatable {
        public var max: Double?
        public var min: Double?
        public init(max: Double? = nil, min: Double? = nil) { self.max = max; self.min = min }
    }
    public var metrics: [String: Limit]

    public init(metrics: [String: Limit]) { self.metrics = metrics }
    public init(contentsOf url: URL) throws { self = try JSONDecoder().decode(Thresholds.self, from: Data(contentsOf: url)) }

    /// One line per metric that is over its limit or missing.
    public func violations(in scorecard: Scorecard) -> [String] {
        var out: [String] = []
        for (key, limit) in metrics.sorted(by: { $0.key < $1.key }) {
            guard let value = scorecard.metrics[key] else { out.append("\(key): no value measured"); continue }
            if let max = limit.max, value > max { out.append("\(key) = \(format(value)) is above the limit \(format(max))") }
            if let min = limit.min, value < min { out.append("\(key) = \(format(value)) is below the limit \(format(min))") }
        }
        return out
    }

    private func format(_ value: Double) -> String { String(format: "%.3f", value) }
}

public enum ScorecardReport {
    /// A Markdown summary; with a baseline, a before column and the change.
    public static func markdown(_ card: Scorecard, baseline: Scorecard? = nil, baselineName: String = "Before", thresholds: Thresholds? = nil) -> String {
        var lines = ["# Tony Stark simulation scorecard", ""]
        lines.append("Mode **\(card.mode)** · \(card.runs) runs · \(card.seedsPerProfile) seeds × \(card.profiles.count) sensor profiles (\(card.profiles.joined(separator: ", "))) · display \(card.display)")
        lines.append("")
        var header = "| Metric | "
        var rule = "| --- | "
        if baseline != nil { header += "\(baselineName) | "; rule += "---: | " }
        header += "Now | "; rule += "---: | "
        if thresholds != nil { header += "Limit | "; rule += "---: | " }
        lines.append(header + "Unit |"); lines.append(rule + "--- |")
        for metric in ScorecardMetrics.all {
            guard let now = card.metrics[metric.key] else { continue }
            func f(_ v: Double) -> String { String(format: "%.\(metric.digits)f", v) }
            var row = "| \(metric.label) | "
            if let baseline { row += (baseline.metrics[metric.key].map(f) ?? "–") + " | " }
            row += f(now) + " | "
            if let thresholds {
                let limit = thresholds.metrics[metric.key]
                if let max = limit?.max { row += "≤ \(f(max)) | " } else if let min = limit?.min { row += "≥ \(f(min)) | " } else { row += "– | " }
            }
            lines.append(row + metric.unit + " |")
        }
        lines.append(""); lines.append("## Scenarios"); lines.append("")
        lines.append("| Scenario | Runs | Exact | Missed | Extra commands |"); lines.append("| --- | ---: | ---: | ---: | ---: |")
        for s in card.scenarios { lines.append("| \(s.name) | \(s.runs) | \(s.exact) | \(s.missed) | \(s.extra) |") }
        if !card.failures.isEmpty {
            lines.append(""); lines.append("## Runs that did not match"); lines.append("")
            for failure in card.failures { lines.append("- \(failure)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

public struct BenchConfiguration {
    public var mode: String
    public var seeds: Int
    public var profiles: [SensorProfile]
    public var scenarios: [ScenarioSpec]
    public var smoothing: CursorSmoothing

    /// The default measures the Phase 0 cursor; pass `.smooth(...)` for the smoothness engine.
    public init(mode: String = "phase0", seeds: Int = 3, profiles: [SensorProfile] = SensorProfile.standard,
                scenarios: [ScenarioSpec] = ScenarioSpec.all, smoothing: CursorSmoothing = .legacy) {
        self.mode = mode; self.seeds = seeds; self.profiles = profiles; self.scenarios = scenarios; self.smoothing = smoothing
    }
}

public enum Bench {
    static func percentile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[max(0, Int((q * Double(sorted.count)).rounded(.up)) - 1)]
    }

    private static func isSubsequence(_ needle: [String], of haystack: [String]) -> Bool {
        var i = 0
        for item in haystack where i < needle.count && item == needle[i] { i += 1 }
        return i == needle.count
    }

    public static func run(_ configuration: BenchConfiguration, progress: ((String) -> Void)? = nil) -> Scorecard {
        var latency: [Double] = [], jitter: [Double] = []
        var overshootPx: [Double] = [], overshootPct: [Double] = [], flickLag: [Double] = [], settle: [Double] = []
        var clickErrors: [Double] = []
        var negativeStreams = 0, negativeWithCommands = 0, negativeCommands = 0, negativeSeconds = 0.0
        var gestureRuns = 0, gestureMissed = 0, gestureExtra = 0
        var summaries: [ScenarioSummary] = []
        var failures: [String] = []
        var runs = 0

        for spec in configuration.scenarios {
            var summary = ScenarioSummary(name: spec.name, kind: spec.kind, runs: 0, exact: 0, missed: 0, extra: 0)
            for profile in configuration.profiles {
                for index in 0..<configuration.seeds {
                    let seed = BenchRunner.seed(scenario: spec.name, profile: profile.name, index: index)
                    let run = BenchRunner.run(spec, profile: profile, seed: seed, smoothing: configuration.smoothing)
                    runs += 1; summary.runs += 1
                    let observed = run.observedKinds, expected = run.scenario.expected
                    var matched = observed == expected
                    if spec.kind == .negative {
                        negativeStreams += 1; negativeCommands += observed.count; negativeSeconds += run.scenario.duration
                        if !observed.isEmpty { negativeWithCommands += 1; summary.extra += 1 }
                    } else {
                        gestureRuns += 1
                        if !isSubsequence(expected, of: observed) { summary.missed += 1; gestureMissed += 1; matched = false }
                        else if observed != expected { summary.extra += 1; gestureExtra += 1 }
                    }
                    if matched { summary.exact += 1 } else if failures.count < 40 {
                        failures.append("\(spec.name) · \(profile.name) · seed \(index): expected \(expected), observed \(observed)")
                    }
                    if let v = Metrics.latencyMs(run) { latency.append(v) }
                    if let v = Metrics.jitterRMS(run) { jitter.append(v) }
                    if let f = Metrics.flick(run) {
                        overshootPx.append(f.overshootPx); overshootPct.append(f.overshootPercent)
                        flickLag.append(f.lagMs); settle.append(f.settleMs)
                    }
                    if let result = Metrics.clickErrorPx(run) {
                        if let error = result {
                            clickErrors.append(error)
                            if error > 12, failures.count < 40 { failures.append("\(spec.name) · \(profile.name) · seed \(index): click landed \(String(format: "%.1f", error)) px from the target") }
                        }
                    }
                }
            }
            summaries.append(summary)
            progress?("\(spec.name): \(summary.exact)/\(summary.runs) exact")
        }

        var metrics: [String: Double] = [:]
        func set(_ key: String, _ value: Double?) { if let value { metrics[key] = value } }
        set("latency_p50_ms", percentile(latency, 0.5)); set("latency_p95_ms", percentile(latency, 0.95))
        set("jitter_rms_px_mean", jitter.isEmpty ? nil : jitter.reduce(0, +) / Double(jitter.count))
        set("jitter_rms_px_p95", percentile(jitter, 0.95))
        set("flick_overshoot_px_p95", percentile(overshootPx, 0.95)); set("flick_overshoot_pct_p95", percentile(overshootPct, 0.95))
        set("flick_lag_ms_p50", percentile(flickLag, 0.5)); set("flick_lag_ms_p95", percentile(flickLag, 0.95))
        set("settle_ms_p50", percentile(settle, 0.5)); set("settle_ms_p95", percentile(settle, 0.95))
        if !clickErrors.isEmpty {
            set("click_hit_rate", Double(clickErrors.filter { $0 <= 12 }.count) / Double(clickErrors.count))
            set("click_error_px_mean", clickErrors.isEmpty ? nil : clickErrors.reduce(0, +) / Double(clickErrors.count))
            set("click_error_px_p95", percentile(clickErrors, 0.95))
        }
        if negativeStreams > 0 {
            set("misfire_stream_rate", Double(negativeWithCommands) / Double(negativeStreams))
            set("misfires_per_minute", Double(negativeCommands) / (negativeSeconds / 60))
        }
        if gestureRuns > 0 {
            set("missed_gesture_rate", Double(gestureMissed) / Double(gestureRuns))
            set("spurious_command_rate", Double(gestureExtra) / Double(gestureRuns))
        }
        return Scorecard(mode: configuration.mode, seedsPerProfile: configuration.seeds,
                         profiles: configuration.profiles.map(\.name),
                         display: "\(Int(BenchRunner.display.width)) × \(Int(BenchRunner.display.height))",
                         runs: runs, metrics: metrics, scenarios: summaries, failures: failures)
    }
}
