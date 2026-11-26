import Foundation
import Simulation

/// The hologram scorecard: numbers, the tables they came from, and a Markdown report.
public struct HologramScorecard: Codable, Equatable {
    public struct Table: Codable, Equatable {
        public var title: String
        public var header: [String]
        public var rows: [[String]]
    }

    public var version = 1
    public var seeds: Int
    public var metrics: [String: Double] = [:]
    public var tables: [Table] = []
    public var failures: [String] = []

    public init(seeds: Int) { self.seeds = seeds }

    public func write(json url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// One line per metric outside its limit, or missing.
    public func violations(_ thresholds: Thresholds) -> [String] {
        thresholds.metrics.sorted { $0.key < $1.key }.flatMap { key, limit -> [String] in
            guard let value = metrics[key] else { return ["\(key): no value measured"] }
            var out: [String] = []
            if let max = limit.max, value > max { out.append(String(format: "%@ = %.3f is above the limit %.3f", key, value, max)) }
            if let min = limit.min, value < min { out.append(String(format: "%@ = %.3f is below the limit %.3f", key, value, min)) }
            return out
        }
    }
}

public struct HologramMetric {
    public let key: String
    public let label: String
    public let unit: String
    public let digits: Int
}

public enum HologramMetrics {
    public static let all: [HologramMetric] = [
        .init(key: "hud_angle_error_pct_p50", label: "HUD element visual angle off its design angle, p50, viewing-angle sizing", unit: "%", digits: 1),
        .init(key: "hud_angle_error_pct_p95", label: "HUD element visual angle off its design angle, p95", unit: "%", digits: 1),
        .init(key: "hud_angle_error_pct_p95_unclamped", label: "Same, p95, elements no clamp is holding", unit: "%", digits: 1),
        .init(key: "hud_angle_error_pct_max_unclamped", label: "Same, max", unit: "%", digits: 1),
        .init(key: "hud_fixed_angle_error_pct_p95", label: "Same, p95, fixed point size (before)", unit: "%", digits: 1),
        .init(key: "hud_clamped_fraction", label: "Element sizes held by a clamp (minimum font, one-point strokes, maximum scale)", unit: "fraction", digits: 3),
        .init(key: "radial_hit_agreement", label: "Radial menu hit-testing agreement with the geometry convention", unit: "fraction", digits: 4),
        .init(key: "radial_geometry_error_deg_max", label: "Drawn wedge centre off its convention angle, max", unit: "°", digits: 6),
        .init(key: "scene_build_us_p50", label: "Scene build, busiest scene, p50", unit: "µs", digits: 1),
        .init(key: "scene_build_us_p99", label: "Scene build, busiest scene, p99", unit: "µs", digits: 1),
        .init(key: "scene_elements_max", label: "Scene elements, busiest scene", unit: "count", digits: 0),
        .init(key: "frame_draw_calls_max", label: "Draw calls per frame, worst scene and display", unit: "count", digits: 0),
        .init(key: "frame_vertices_max", label: "Vertices per frame, worst", unit: "count", digits: 0),
        .init(key: "frame_overdraw_max", label: "Overdraw (shaded pixels over display pixels), worst", unit: "×", digits: 2),
        .init(key: "frame_estimated_ms_max", label: "Modelled hologram cost on a base M1, worst (budget 8 ms of 16.7)", unit: "ms", digits: 2),
        .init(key: "frame_budget_fraction_max", label: "Largest share of any frame budget used", unit: "fraction", digits: 3),
        .init(key: "idle_scene_empty", label: "Idle states that produce an empty scene", unit: "fraction", digits: 3),
        .init(key: "cue_peak_max", label: "Loudest cue sample", unit: "full scale", digits: 3),
        .init(key: "cue_clipped_samples", label: "Clipped samples across all cues", unit: "count", digits: 0),
        .init(key: "cue_clicks", label: "Clicks (edge steps and jumps) across all cues", unit: "count", digits: 0),
        .init(key: "cue_distinct_min", label: "Least distinct pair of cues (octaves of duration and centroid, shape)", unit: "distance", digits: 2),
        .init(key: "cue_pitch_error_pct_max", label: "Pitched cue off its intended frequency, max", unit: "%", digits: 2),
        .init(key: "cue_latency_ms_p99", label: "Event to first sample at the mixer, p99", unit: "ms", digits: 2),
        .init(key: "cue_latency_ms_max", label: "Event to first sample at the mixer, max", unit: "ms", digits: 2),
        .init(key: "cue_starts_per_second_max", label: "Cue starts in any second of the event storm", unit: "count", digits: 0),
        .init(key: "cue_voices_max", label: "Simultaneous voices in the event storm", unit: "count", digits: 0),
        .init(key: "cue_storm_peak_max", label: "Mixer output peak in the event storm", unit: "full scale", digits: 3),
        .init(key: "panel_sample_rate_hz_max", label: "System sampler rate, driven at 240 Hz", unit: "Hz", digits: 2),
        .init(key: "panel_history_kib", label: "System sampler history memory", unit: "KiB", digits: 1),
        .init(key: "plugin_dispatch_us_p99", label: "Plugin command dispatch (perform returns), p99", unit: "µs", digits: 1),
        .init(key: "plugin_passthrough_us_p99", label: "Other commands through the dispatching executor, p99", unit: "µs", digits: 3),
        .init(key: "plugin_baseline_us_p99", label: "Same commands on the bare executor, p99", unit: "µs", digits: 3),
        .init(key: "plugin_passthrough_us_p99_under_load", label: "Pass-through p99 while a plugin hangs, crashes or floods", unit: "µs", digits: 3),
        .init(key: "plugin_isolation_rate", label: "Hostile plugin scenarios contained", unit: "fraction", digits: 3),
        .init(key: "manifest_validation_rate", label: "Invalid manifests, collisions and escalations rejected", unit: "fraction", digits: 3),
        .init(key: "manifest_false_rejection_rate", label: "Valid manifests rejected", unit: "fraction", digits: 3),
        .init(key: "stress_events", label: "Events in the stress stream", unit: "count", digits: 0),
        .init(key: "stress_frame_us_p99", label: "Stress frame (scene, sound, cost model), p99", unit: "µs", digits: 1),
        .init(key: "stress_frame_us_max", label: "Stress frame, max", unit: "µs", digits: 1),
        .init(key: "stress_elements_max", label: "Scene elements in the stress stream, max", unit: "count", digits: 0),
        .init(key: "stress_returns_to_idle", label: "Stress stream ends in an empty scene", unit: "fraction", digits: 1),
        .init(key: "stress_plugin_ignored_fraction", label: "Plugin commands in the stress stream the queue refused", unit: "fraction", digits: 3)
    ]
}

enum Stats {
    static func percentile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[max(0, min(sorted.count - 1, Int((q * Double(sorted.count)).rounded(.up)) - 1))]
    }

    static func microseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
    }
}

extension HologramScorecard {
    public func markdown(thresholds: Thresholds? = nil) -> String {
        var lines = ["# Tony Stark hologram and plugin scorecard", "", "\(seeds) seeds · simulated displays from 10-inch notebooks to a 120-inch projector, an event storm, hostile plugins", ""]
        lines.append(thresholds == nil ? "| Metric | Value | Unit |" : "| Metric | Value | Limit | Unit |")
        lines.append(thresholds == nil ? "| --- | ---: | --- |" : "| --- | ---: | ---: | --- |")
        for metric in HologramMetrics.all {
            guard let value = metrics[metric.key] else { continue }
            func f(_ v: Double) -> String { String(format: "%.\(metric.digits)f", v) }
            var row = "| \(metric.label) | \(f(value)) | "
            if let thresholds {
                let limit = thresholds.metrics[metric.key]
                row += limit?.max.map { "≤ \(f($0))" } ?? limit?.min.map { "≥ \(f($0))" } ?? "–"
                row += " | "
            }
            lines.append(row + metric.unit + " |")
        }
        for table in tables {
            lines += ["", "## \(table.title)", "", "| " + table.header.joined(separator: " | ") + " |", "| " + table.header.map { _ in "---" }.joined(separator: " | ") + " |"]
            lines += table.rows.map { "| " + $0.joined(separator: " | ") + " |" }
        }
        if !failures.isEmpty { lines += ["", "## Scenarios that failed", ""] + failures.map { "- \($0)" } }
        return lines.joined(separator: "\n") + "\n"
    }
}
