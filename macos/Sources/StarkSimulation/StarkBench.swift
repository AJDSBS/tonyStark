import Foundation
import Gestures
import Intent
import Perception
import Simulation

public struct StarkMetric {
    public let key: String
    public let label: String
    public let unit: String
    public let digits: Int

    init(key: String, label: String, unit: String, direction: Direction, digits: Int) {
        self.key = key; self.label = label; self.unit = unit; self.digits = digits
    }
}

/// The numbers the Stark scorecard reports, in the order they appear.
public enum StarkMetrics {
    public static let all: [StarkMetric] = [
        StarkMetric(key: "gesture_hit_rate", label: "Gesture runs that made exactly the expected commands and HUD events", unit: "fraction", direction: .higherIsBetter, digits: 3),
        StarkMetric(key: "gesture_hit_rate_min", label: "The same for the weakest gesture", unit: "fraction", direction: .higherIsBetter, digits: 3),
        StarkMetric(key: "missed_rate", label: "Gesture runs missing an expected command or event", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        StarkMetric(key: "spurious_rate", label: "Gesture runs with extra commands", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        StarkMetric(key: "time_to_command_ms_p50", label: "Gesture finished to command, p50", unit: "ms", direction: .lowerIsBetter, digits: 0),
        StarkMetric(key: "time_to_command_ms_p95", label: "Gesture finished to command, p95", unit: "ms", direction: .lowerIsBetter, digits: 0),
        StarkMetric(key: "negative_misfire_rate", label: "Near-miss and ordinary streams with a Stark command or event", unit: "fraction", direction: .lowerIsBetter, digits: 4),
        StarkMetric(key: "negative_misfires_per_minute", label: "Stark false fires on those streams", unit: "per minute", direction: .lowerIsBetter, digits: 3),
        StarkMetric(key: "ambient_false_fires_per_hour", label: "Stark false fires in the simulated ambient day", unit: "per hour", direction: .lowerIsBetter, digits: 2),
        StarkMetric(key: "ambient_hours", label: "Simulated hours behind that rate", unit: "h", direction: .higherIsBetter, digits: 1),
        StarkMetric(key: "pipeline_frame_us_p99", label: "Gestures and Intent time per frame, p99", unit: "µs", direction: .lowerIsBetter, digits: 0)
    ]
}

public struct StarkScorecard: Codable, Equatable {
    public struct Row: Codable, Equatable {
        public var name: String
        public var gesture: String
        public var kind: ScenarioKind
        public var runs: Int
        /// Positive runs that matched exactly, or negative runs with no Stark command or event.
        public var clean: Int
        public var missed: Int
        public var extra: Int
        public var timeToCommandMsP50: Double?
        public var timeToCommandMsP95: Double?
    }

    public var version = 1
    public var seeds: Int
    public var profiles: [String]
    public var runs: Int
    public var metrics: [String: Double]
    public var rows: [Row]
    public var failures: [String]

    public func write(json url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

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

/// The Stark-gesture scorecard (`tonystark-bench --suite stark`): every Stark gesture in every direction on every sensor
/// profile, the near misses for each, and an ambient day that must not trigger any of them.
public enum StarkBench {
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

    /// What the single-hand machine does on the way to a Stark gesture (aim, click, grab and drag); not what the scorecard judges.
    static let plumbing: Set<String> = ["moveCursor", "clickSelectingWindow", "grab", "drag"]

    /// Commands only a Stark gesture issues.
    static func isStarkCommand(_ kind: String) -> Bool {
        ["zoom", "rotate", "moveWindowToDisplay", "closeGrabbedWindow", "dismiss", "switchSpace.left", "switchSpace.right"].contains(kind) || kind.hasPrefix("plugin.")
    }

    /// Every sensor profile the card sweeps: the four standard ones and the same four with twice the tracker error.
    public static var profiles: [SensorProfile] {
        SensorProfile.standard + SensorProfile.standard.map { var p = $0; p.noise = .noisy; p.name += "-noisy"; return p }
    }

    static func falseFires(_ run: RunResult) -> [String] {
        run.observedKinds.filter(isStarkCommand) + run.hologramEvents.map(\.event).filter(\.isStarkOutcome).map(\.name)
    }

    static func play(_ c: StarkCase, profile: SensorProfile, seed: UInt64, interaction: InteractionProfile = .standard) -> RunResult {
        BenchRunner.run(c.scenario, profile: profile, seed: seed, smoothing: .smooth(.standard), replaySession: c.session, interaction: interaction)
    }

    public static func run(seeds: Int, ambientHours: Double, specs: [StarkSpec]? = nil, profiles: [SensorProfile] = StarkBench.profiles,
                           progress: ((String) -> Void)? = nil) -> StarkScorecard {
        var rows: [StarkScorecard.Row] = []
        var failures: [String] = []
        var runs = 0
        var frameMicros: [Double] = []
        var positive = (runs: 0, hits: 0, missed: 0, extra: 0)
        var byGesture: [String: (runs: Int, hits: Int)] = [:]
        var allTimes: [Double] = []
        var negativeRuns = 0, negativeFires = 0, negativeFireEvents = 0, negativeSeconds = 0.0

        let selected = specs ?? (StarkScenarios.positives + StarkScenarios.negatives)
        for spec in selected {
            var row = StarkScorecard.Row(name: spec.name, gesture: spec.gesture, kind: spec.kind, runs: 0, clean: 0, missed: 0, extra: 0)
            var times: [Double] = []
            for profile in profiles {
                for index in 0..<seeds {
                    let seed = BenchRunner.seed(scenario: spec.name, profile: profile.name, index: index)
                    var random = SeededRandom(seed: seed).forked("scenario")
                    let c = spec.make(profile, &random)
                    let run = play(c, profile: profile, seed: seed)
                    runs += 1; row.runs += 1; frameMicros += run.frameMicroseconds
                    let observed = run.observedKinds.filter { !plumbing.contains($0) }, events = run.hologramEvents.map(\.event.name)
                    let expected = c.scenario.expected.filter { !plumbing.contains($0) }
                    if spec.kind == .positive {
                        positive.runs += 1
                        let kindsHit = observed == expected, eventsHit = isSubsequence(c.events, of: events)
                        var hit = kindsHit && eventsHit
                        if !(isSubsequence(expected, of: observed) && eventsHit) { row.missed += 1; positive.missed += 1; hit = false }
                        else if !hit { row.extra += 1; positive.extra += 1 }
                        if hit {
                            row.clean += 1; positive.hits += 1
                        } else if failures.count < 60 {
                            failures.append("\(spec.name) · \(profile.name) · seed \(index): expected \(expected) with \(c.events), observed \(observed) with \(events.filter { $0 != "windowMoved" && $0 != "transform" && !$0.hasPrefix("radialHighlighted") })")
                        }
                        byGesture[spec.gesture, default: (0, 0)].runs += 1
                        if hit { byGesture[spec.gesture]!.hits += 1 }
                        if let complete = c.completeAt, let last = expected.last,
                           let command = run.commands.first(where: { RunResult.kinds([$0]).last == last && $0.time >= run.stream.epoch + complete - 0.5 }) {
                            let ms = (command.time - run.stream.epoch - complete) * 1000
                            times.append(ms); allTimes.append(ms)
                        }
                    } else {
                        let fires = falseFires(run)
                        negativeRuns += 1; negativeSeconds += c.scenario.duration
                        if fires.isEmpty { row.clean += 1 } else {
                            negativeFires += 1; negativeFireEvents += fires.count; row.extra += 1
                            if failures.count < 60 { failures.append("\(spec.name) · \(profile.name) · seed \(index): false fire \(Array(Set(fires)).sorted())") }
                        }
                    }
                }
            }
            row.timeToCommandMsP50 = percentile(times, 0.5); row.timeToCommandMsP95 = percentile(times, 0.95)
            rows.append(row)
            progress?("\(spec.name): \(row.clean)/\(row.runs) \(spec.kind == .positive ? "exact" : "clean")")
        }

        var ambientFires = 0, ambientSeconds = 0.0
        if ambientHours > 0, specs == nil {
            let day = ScenarioSpec.day
            let total = day.reduce(0) { $0 + $1.weight }
            var chooser = SeededRandom(seed: BenchRunner.seed(scenario: "stark-ambient", profile: "all", index: 0))
            var n = 0
            var fireNames: [String: Int] = [:]
            while ambientSeconds < ambientHours * 3600 {
                var pick = chooser.int(0...(total - 1))
                var chosen = day[0].spec
                for entry in day { if pick < entry.weight { chosen = entry.spec; break }; pick -= entry.weight }
                let profile = profiles[n % profiles.count]
                let seed = BenchRunner.seed(scenario: chosen.name, profile: profile.name, index: n)
                n += 1
                let run = BenchRunner.run(chosen, profile: profile, seed: seed, smoothing: .smooth(.standard), interaction: .standard)
                runs += 1; frameMicros += run.frameMicroseconds
                ambientSeconds += run.scenario.duration
                let fires = falseFires(run)
                if !fires.isEmpty {
                    ambientFires += 1; fireNames[chosen.name, default: 0] += 1
                    if failures.count < 60 { failures.append("ambient · \(chosen.name) · \(profile.name) · seed \(seed): false fire \(Array(Set(fires)).sorted())") }
                }
            }
            progress?("ambient: \(n) runs, false fires by scenario \(fireNames.sorted { $0.key < $1.key })")
        }

        var metrics: [String: Double] = [:]
        func set(_ key: String, _ value: Double?) { if let value, value.isFinite { metrics[key] = value } }
        if positive.runs > 0 {
            set("gesture_hit_rate", Double(positive.hits) / Double(positive.runs))
            set("missed_rate", Double(positive.missed) / Double(positive.runs))
            set("spurious_rate", Double(positive.extra) / Double(positive.runs))
            set("gesture_hit_rate_min", byGesture.values.map { Double($0.hits) / Double($0.runs) }.min())
            for (gesture, value) in byGesture { set("hit_rate.\(gesture)", Double(value.hits) / Double(value.runs)) }
        }
        set("time_to_command_ms_p50", percentile(allTimes, 0.5)); set("time_to_command_ms_p95", percentile(allTimes, 0.95))
        if negativeRuns > 0 {
            set("negative_misfire_rate", Double(negativeFires) / Double(negativeRuns))
            set("negative_misfires_per_minute", Double(negativeFireEvents) / (negativeSeconds / 60))
        }
        if ambientSeconds > 0 {
            set("ambient_false_fires_per_hour", Double(ambientFires) / (ambientSeconds / 3600)); set("ambient_hours", ambientSeconds / 3600)
        }
        set("pipeline_frame_us_p99", percentile(frameMicros, 0.99))
        return StarkScorecard(seeds: seeds, profiles: profiles.map(\.name), runs: runs, metrics: metrics, rows: rows, failures: failures)
    }

    public static func markdown(_ card: StarkScorecard, thresholds: Thresholds? = nil) -> String {
        var lines = ["# Tony Stark gesture scorecard", ""]
        lines.append("\(card.runs) runs · \(card.seeds) seeds × \(card.profiles.count) sensor profiles (\(card.profiles.joined(separator: ", ")))")
        lines.append("")
        lines.append(thresholds == nil ? "| Metric | Now | Unit |" : "| Metric | Now | Limit | Unit |")
        lines.append(thresholds == nil ? "| --- | ---: | --- |" : "| --- | ---: | ---: | --- |")
        func format(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }
        var definitions = StarkMetrics.all
        for key in card.metrics.keys.filter({ $0.hasPrefix("hit_rate.") }).sorted() {
            definitions.append(StarkMetric(key: key, label: "Hit rate, \(key.dropFirst(9))", unit: "fraction", direction: .higherIsBetter, digits: 3))
        }
        for metric in definitions {
            guard let value = card.metrics[metric.key] else { continue }
            var row = "| \(metric.label) | \(format(value, metric.digits)) | "
            if let thresholds {
                let limit = thresholds.metrics[metric.key]
                if let max = limit?.max { row += "≤ \(format(max, metric.digits)) | " } else if let min = limit?.min { row += "≥ \(format(min, metric.digits)) | " } else { row += "– | " }
            }
            lines.append(row + metric.unit + " |")
        }
        lines.append(""); lines.append("## Scenarios"); lines.append("")
        lines.append("| Scenario | Kind | Runs | Exact or clean | Missed | Extra or false fires | Time to command p50 | p95 |")
        lines.append("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |")
        for row in card.rows {
            lines.append("| \(row.name) | \(row.kind.rawValue) | \(row.runs) | \(row.clean) | \(row.missed) | \(row.extra) | \(row.timeToCommandMsP50.map { format($0, 0) + " ms" } ?? "–") | \(row.timeToCommandMsP95.map { format($0, 0) + " ms" } ?? "–") |")
        }
        if !card.failures.isEmpty {
            lines.append(""); lines.append("## Runs that did not match"); lines.append("")
            for failure in card.failures { lines.append("- \(failure)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Runs the suite, writes stark.json and stark.md to --out, and returns the process exit status.
    public static func main(arguments: [String]) -> Int32 {
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let all = StarkScenarios.positives + StarkScenarios.negatives
        if let trace = option("--trace") {
            guard let spec = all.first(where: { $0.name == trace }),
                  let profile = (profiles + SensorProfile.standard).first(where: { $0.name == (option("--profile") ?? "25fps-slow") }) else {
                FileHandle.standardError.write(Data("unknown scenario or profile\n".utf8)); return 2
            }
            let seed = BenchRunner.seed(scenario: spec.name, profile: profile.name, index: option("--seed").flatMap(Int.init) ?? 0)
            var random = SeededRandom(seed: seed).forked("scenario")
            let c = spec.make(profile, &random)
            let result = play(c, profile: profile, seed: seed)
            print(BenchTrace.describe(result))
            print("status lines: \(result.gestureLabels.joined(separator: " | "))")
            for entry in result.hologramEvents where entry.event.name != "windowMoved" && entry.event.name != "transform" {
                print(String(format: "%7.3f  hologram %@", entry.time - result.stream.epoch, entry.event.name))
            }
            return 0
        }
        let seeds = option("--seeds").flatMap(Int.init) ?? 3
        let ambientHours = option("--ambient-hours").flatMap(Double.init) ?? 3
        let out = URL(fileURLWithPath: option("--out") ?? "bench-results")
        let quiet = arguments.contains("--quiet")
        let filter = option("--scenario")
        let specs = filter.map { text in all.filter { $0.name.contains(text) } }
        let card = run(seeds: seeds, ambientHours: ambientHours, specs: specs) { line in if !quiet { print(line) } }
        let path = option("--stark-thresholds") ?? (option("--suite") == "all" ? nil : option("--thresholds"))
        let thresholds = path.flatMap { try? Thresholds(contentsOf: URL(fileURLWithPath: $0)) }
        if let path, thresholds == nil {
            FileHandle.standardError.write(Data("could not read \(path)\n".utf8)); return 2
        }
        let report = markdown(card, thresholds: thresholds)
        do {
            try card.write(json: out.appendingPathComponent("stark.json"))
            try report.write(to: out.appendingPathComponent("stark.md"), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8)); return 2
        }
        print(report)
        guard let thresholds, filter == nil else { return 0 }
        let violations = card.violations(thresholds)
        for violation in violations { FileHandle.standardError.write(Data("REGRESSION \(violation)\n".utf8)) }
        if violations.isEmpty { print("All \(thresholds.metrics.count) stark thresholds met.") }
        return violations.isEmpty ? 0 : 1
    }
}
