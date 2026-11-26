import Foundation

public enum UniversalReport {
    public static func markdown(_ card: Scorecard, thresholds: Thresholds? = nil) -> String {
        var lines = ["# Tony Stark universal-UX scorecard", ""]
        lines.append("\(card.profiles.count) simulated people × \(card.seedsPerProfile) seeds · \(card.runs) simulated runs · each person is set up through the real onboarding flow, then aims, clicks and gestures with the calibration and profile it produced.")
        lines.append("")
        lines.append("| Metric | Now | Limit | Unit |"); lines.append("| --- | ---: | ---: | --- |")
        for metric in ScorecardMetrics.universal {
            guard let now = card.metrics[metric.key] else { continue }
            func f(_ v: Double) -> String { String(format: "%.\(metric.digits)f", v) }
            var limit = "–"
            if let l = thresholds?.metrics[metric.key] {
                if let max = l.max { limit = "≤ " + f(max) } else if let min = l.min { limit = "≥ " + f(min) }
            }
            lines.append("| \(metric.label) | \(f(now)) | \(limit) | \(metric.unit) |")
        }
        if let segments = card.segments, !segments.isEmpty {
            lines.append(""); lines.append("## By slice of the population"); lines.append("")
            lines.append("| Slice | People | Setup p95 (s) | Aim error p95 (%) | Click hit | Gestures | Jitter (px) | Latency p95 (ms) |")
            lines.append("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
            func cell(_ m: [String: Double], _ key: String, _ digits: Int) -> String { m[key].map { String(format: "%.\(digits)f", $0) } ?? "–" }
            for s in segments {
                lines.append("| \(s.axis): \(s.value) | \(s.users) | \(cell(s.metrics, "setup_seconds_p95", 0)) | \(cell(s.metrics, "aim_error_pct_p95", 2)) | \(cell(s.metrics, "click_hit_rate", 2)) | \(cell(s.metrics, "gesture_hit_rate", 3)) | \(cell(s.metrics, "jitter_ref_px_mean", 2)) | \(cell(s.metrics, "latency_p95_ms", 1)) |")
            }
        }
        lines.append(""); lines.append("## Gestures and ambient behavior"); lines.append("")
        lines.append("| Scenario | Runs | Exact | Missed | Extra commands |"); lines.append("| --- | ---: | ---: | ---: | ---: |")
        for s in card.scenarios { lines.append("| \(s.name) | \(s.runs) | \(s.exact) | \(s.missed) | \(s.extra) |") }
        if !card.failures.isEmpty {
            lines.append(""); lines.append("## Runs that did not match"); lines.append("")
            for failure in card.failures { lines.append("- \(failure)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
