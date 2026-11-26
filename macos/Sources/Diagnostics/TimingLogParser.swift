import Foundation

/// One line of timing.log as numbers only.
public struct TimingLogEntry: Codable, Equatable {
    public var at: Date
    public var fps: Double
    public var motionToActionP50Ms: Double?
    public var motionToActionP95Ms: Double?
    public var actionSamples: Int
    public var inferenceP50Ms: Double?
    public var inferenceP95Ms: Double?
    public var queueP50Ms: Double?
    public var queueP95Ms: Double?
    public var gestureP50Ms: Double?
    public var gestureP95Ms: Double?
}

/// Reads the lines TimingLog writes. A line that does not match the format exactly is skipped, so
/// nothing but numbers ever comes out of a log file, whatever else someone put in it.
public enum TimingLogParser {
    public static func parse(_ text: String, last limit: Int = 60) -> [TimingLogEntry] {
        let entries = text.split(separator: "\n").compactMap { entry(String($0)) }
        return Array(entries.suffix(limit))
    }

    static func entry(_ line: String) -> TimingLogEntry? {
        guard line.utf8.count < 400, let space = line.firstIndex(of: " ") else { return nil }
        let stamp = String(line[..<space])
        guard let date = ISO8601DateFormatter().date(from: stamp) else { return nil }
        let fields = line[line.index(after: space)...].components(separatedBy: " · ")
        guard fields.count == 5, fields[0].hasSuffix(" fps"), let fps = number(String(fields[0].dropLast(4))),
              let action = pair(fields[1], prefix: "motion→action p50/p95 ", suffix: " ms (n="),
              let inference = pair(fields[2], prefix: "inference ", suffix: ""),
              let queue = pair(fields[3], prefix: "queue ", suffix: ""),
              let gesture = pair(fields[4], prefix: "gesture ", suffix: "") else { return nil }
        let samples = fields[1].components(separatedBy: " ms (n=").last.flatMap { Int($0.dropLast()) } ?? 0
        return TimingLogEntry(
            at: date, fps: fps, motionToActionP50Ms: action.0, motionToActionP95Ms: action.1, actionSamples: samples,
            inferenceP50Ms: inference.0, inferenceP95Ms: inference.1, queueP50Ms: queue.0, queueP95Ms: queue.1,
            gestureP50Ms: gesture.0, gestureP95Ms: gesture.1)
    }

    private static func number(_ text: String) -> Double? {
        guard !text.isEmpty, text.utf8.count <= 12,
              text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E }), let value = Double(text), value.isFinite else { return nil }
        return value
    }

    /// "a/b" in milliseconds, or the dash that means no samples.
    private static func pair(_ field: String, prefix: String, suffix: String) -> (Double?, Double?)? {
        guard field.hasPrefix(prefix) else { return nil }
        var rest = String(field.dropFirst(prefix.count))
        if !suffix.isEmpty {
            guard let range = rest.range(of: suffix) else { return nil }
            rest = String(rest[..<range.lowerBound])
        }
        if rest == "–" { return (nil, nil) }
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let p50 = number(String(parts[0])), let p95 = number(String(parts[1])) else { return nil }
        return (p50, p95)
    }
}
