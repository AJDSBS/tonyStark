import Foundation
import Gestures
import Intent
import Perception

public struct UniversalConfiguration {
    public var users: [SyntheticUser]
    public var seeds: Int
    /// Hours of ordinary desk behavior to play for the misfire rate.
    public var ambientHours: Double

    public init(users: [SyntheticUser] = Population.standard(), seeds: Int = 2, ambientHours: Double = 8) {
        self.users = users; self.seeds = seeds; self.ambientHours = ambientHours
    }
}

extension ScorecardMetrics {
    /// What the universal card reports, in the order it appears.
    public static let universal: [MetricDefinition] = [
        .init(key: "setup_success_rate", label: "People who finish setup", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "setup_seconds_p50", label: "Setup time p50, with permission dialogs", unit: "s", direction: .lowerIsBetter, digits: 0),
        .init(key: "setup_seconds_p95", label: "Setup time p95, with permission dialogs", unit: "s", direction: .lowerIsBetter, digits: 0),
        .init(key: "setup_active_seconds_p95", label: "Setup time p95, without permission dialogs", unit: "s", direction: .lowerIsBetter, digits: 0),
        .init(key: "aim_error_pct_mean", label: "Where the cursor lands against where meant, mean", unit: "% of display width", direction: .lowerIsBetter, digits: 2),
        .init(key: "aim_error_pct_p95", label: "Where the cursor lands against where meant, p95", unit: "% of display width", direction: .lowerIsBetter, digits: 2),
        .init(key: "aim_error_large_pct_p95", label: "The same on TVs, projectors and ultrawides, adaptive calibration", unit: "% of display width", direction: .lowerIsBetter, digits: 2),
        .init(key: "aim_error_large_fixed_pct_p95", label: "The same with the old four fixed targets", unit: "% of display width", direction: .lowerIsBetter, digits: 2),
        .init(key: "click_hit_rate", label: "Clicks within 1.5% of display width of the target", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "click_error_pct_p95", label: "Click error p95", unit: "% of display width", direction: .lowerIsBetter, digits: 2),
        .init(key: "latency_p50_ms", label: "Motion-to-cursor latency p50", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "latency_p95_ms", label: "Motion-to-cursor latency p95", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "jitter_ref_px_mean", label: "Still-hand jitter, mean (steady hands)", unit: "px RMS at 2560 wide", direction: .lowerIsBetter, digits: 2),
        .init(key: "jitter_ref_px_p95", label: "Still-hand jitter, p95 (steady hands)", unit: "px RMS at 2560 wide", direction: .lowerIsBetter, digits: 2),
        .init(key: "tremor_jitter_ref_px_mean", label: "Still-hand jitter with a tremor, stabilization on", unit: "px RMS at 2560 wide", direction: .lowerIsBetter, digits: 2),
        .init(key: "tremor_jitter_off_ref_px_mean", label: "The same with stabilization off", unit: "px RMS at 2560 wide", direction: .lowerIsBetter, digits: 2),
        .init(key: "tremor_latency_p95_ms", label: "Motion-to-cursor latency p95 with a tremor", unit: "ms", direction: .lowerIsBetter, digits: 1),
        .init(key: "gesture_hit_rate", label: "Gestures recognized, personal classifier", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_hit_rate_default", label: "The same with the shipped thresholds", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_hit_rate_stiff", label: "Stiff fingers, personal classifier", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_hit_rate_stiff_default", label: "Stiff fingers, shipped thresholds", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_hit_rate_poor_light", label: "Poor light, with lighting compensation", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_hit_rate_poor_light_off", label: "Poor light, without it", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "gesture_spurious_rate", label: "Gesture runs with extra commands", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "one_handed_hit_rate", label: "One-handed users: commands reached", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "dwell_click_hit_rate", label: "Dwell clicks that happen", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "misfires_per_hour", label: "Commands with no gesture, per hour of ordinary desk behavior", unit: "per hour", direction: .lowerIsBetter, digits: 2),
        .init(key: "cursor_wakes_per_hour", label: "Cursor woken by a held point with no click or other command, per hour", unit: "per hour", direction: .lowerIsBetter, digits: 2),
        .init(key: "ambient_hours", label: "Simulated hours behind that rate", unit: "h", direction: .higherIsBetter, digits: 1),
        .init(key: "pipeline_frame_us_p99", label: "Gestures and Intent time per frame, p99", unit: "µs", direction: .lowerIsBetter, digits: 0)
    ]
}

/// The Phase 2 card: a population of simulated people, each set up through the real onboarding flow and then
/// asked to aim, click and gesture, plus hours of ordinary behavior that must do nothing.
public enum UniversalBench {
    private struct UserRun {
        var user: SyntheticUser
        var outcome: OnboardingOutcome
        var aimErrors: [Double] = []
        var clickErrors: [Double] = []
        var latencyMs: Double?
        var jitterRef: Double?
        var jitterOffRef: Double?
        var gesture = (hit: 0, total: 0, extra: 0)
        var gestureDefault = (hit: 0, total: 0)
        var gestureNoLight = (hit: 0, total: 0)
        var dwell = (hit: 0, total: 0)
        var fixedAimErrors: [Double] = []
    }

    private static func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }

    private static func isSubsequence(_ needle: [String], of haystack: [String]) -> Bool {
        var i = 0
        for item in haystack where i < needle.count && item == needle[i] { i += 1 }
        return i == needle.count
    }

    /// Where the cursor settled during a target visit against where the person meant it, as a share of display width.
    private static func aimError(_ run: RunResult, _ visit: TargetVisit) -> Double {
        let epoch = run.stream.epoch
        let samples = run.cursor.compactMap { s -> CGPoint? in
            guard let p = s.position, s.wall >= epoch + visit.end - 0.3, s.wall <= epoch + visit.end else { return nil }
            return p
        }
        guard samples.count >= 3, let bounds = run.session.layout.displays.first else { return 0.25 }
        let mean = CGPoint(x: samples.map(\.x).reduce(0, +) / Double(samples.count), y: samples.map(\.y).reduce(0, +) / Double(samples.count))
        let want = CGPoint(x: bounds.x + visit.display.x * bounds.width, y: bounds.y + visit.display.y * bounds.height)
        return min(0.25, hypot(mean.x - want.x, mean.y - want.y) / bounds.width)
    }

    private static func clickError(_ run: RunResult, _ visit: TargetVisit) -> Double {
        let epoch = run.stream.epoch
        guard let bounds = run.session.layout.displays.first else { return 0.25 }
        for entry in run.commands where entry.time >= epoch + visit.end {
            if case .click(let at, _) = entry.command {
                let want = CGPoint(x: bounds.x + visit.display.x * bounds.width, y: bounds.y + visit.display.y * bounds.height)
                return min(0.25, hypot(at.x - want.x, at.y - want.y) / bounds.width)
            }
        }
        return 0.25
    }

    private static func session(_ user: SyntheticUser, _ calibration: Calibration, pinch: Double) -> ReplaySession {
        ReplaySession(layout: user.layout, routes: [Route(cameraID: "sim", displayID: 1, mapping: calibration)], selectedCameraID: "sim",
                      pinchSensitivity: pinch)
    }

    public static func run(_ configuration: UniversalConfiguration, progress: ((String) -> Void)? = nil) -> Scorecard {
        var runs: [UserRun] = []
        var failures: [String] = []
        var frameMicros: [Double] = []
        var runCount = 0
        var gestureSummaries: [String: ScenarioSummary] = [:]
        var firstOutcomes: [(user: SyntheticUser, outcome: OnboardingOutcome)] = []

        for (userIndex, user) in configuration.users.enumerated() {
            for index in 0..<configuration.seeds {
                let seed = BenchRunner.seed(scenario: "onboarding", profile: user.sensor.name, index: index)
                let outcome = OnboardingSimulation.run(user: user, seed: seed)
                runCount += 1
                var record = UserRun(user: user, outcome: outcome)
                guard outcome.completed, let calibration = outcome.calibration else {
                    failures.append("\(user.id) · seed \(index): setup did not finish in time (\(outcome.log.last ?? "no progress"))")
                    runs.append(record); continue
                }
                if index == 0 { firstOutcomes.append((user, outcome)) }
                var sensor = user.sensor
                sensor.lighting = outcome.lighting
                let personal = user.interaction(pose: outcome.profile)
                let shipped = user.interaction(pose: .standard, adapts: false)
                let personalSession = session(user, calibration, pinch: outcome.profile.pinchSensitivity)
                let shippedSession = session(user, calibration, pinch: 0.4)
                func play(_ scenario: Scenario, _ interaction: InteractionProfile, _ replaySession: ReplaySession, salt: String) -> RunResult {
                    let runSeed = BenchRunner.seed(scenario: scenario.name + salt, profile: user.id, index: index)
                    let result = BenchRunner.run(scenario, profile: sensor, seed: runSeed, smoothing: .smooth(.standard),
                                                 replaySession: replaySession, interaction: interaction)
                    runCount += 1; frameMicros += result.frameMicroseconds
                    return result
                }
                func random(_ name: String) -> SeededRandom { SeededRandom(seed: seed).forked(name) }

                var r = random("hold")
                let hold = play(UserScenarios.holdStill(user, &r), personal, personalSession, salt: "")
                if let jitter = Metrics.jitterRMS(hold) { record.jitterRef = jitter * 2560 / user.display.widthPoints }
                if user.hasTremor {
                    var off = personal; off.accessibility.stabilization = .off
                    let result = play(UserScenarios.holdStill(user, &r), off, personalSession, salt: "-off")
                    record.jitterOffRef = Metrics.jitterRMS(result).map { $0 * 2560 / user.display.widthPoints }
                }
                r = random("sweep")
                record.latencyMs = Metrics.latencyMs(play(UserScenarios.sweep(user, &r), personal, personalSession, salt: ""))
                r = random("targets")
                HandTimeline.holdStretch = user.accessibility.timeScale
                let targets = UserScenarios.targets(user, &r)
                HandTimeline.holdStretch = 1
                let targetRun = play(targets, personal, personalSession, salt: "")
                record.aimErrors = targets.targets.map { aimError(targetRun, $0) }
                r = random("click")
                HandTimeline.holdStretch = user.accessibility.timeScale
                let click = UserScenarios.click(user, &r)
                HandTimeline.holdStretch = 1
                let clickRun = play(click, personal, personalSession, salt: "")
                record.clickErrors = [clickError(clickRun, click.targets[0])]
                if user.accessibility.dwellClick != nil {
                    r = random("dwell")
                    let result = play(UserScenarios.dwell(user, &r), personal, personalSession, salt: "")
                    record.dwell.total += 1
                    if isSubsequence(["moveCursor", "click"], of: result.observedKinds) { record.dwell.hit += 1 }
                }
                // Fixed four targets, on the displays where the plan has more.
                if outcome.targets > 4 {
                    let classicPlan = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 1440, heightPoints: 900))
                    let classic = OnboardingSimulation.run(user: user, seed: seed, plan: classicPlan)
                    runCount += 1
                    if classic.completed, let mapping = classic.calibration {
                        let result = play(targets, personal, session(user, mapping, pinch: classic.profile.pinchSensitivity), salt: "-fixed")
                        record.fixedAimErrors = targets.targets.map { aimError(result, $0) }
                    }
                }

                for spec in UserScenarios.gestureSpecs(for: user) {
                    var g = random(spec.name)
                    HandTimeline.holdStretch = user.accessibility.timeScale
                    let scenario = spec.make(sensor, &g)
                    HandTimeline.holdStretch = 1
                    let expected = scenario.expected
                    func score(_ result: RunResult) -> (hit: Bool, extra: Bool) {
                        let observed = result.observedKinds
                        let hit = isSubsequence(expected, of: observed)
                        return (hit, hit && observed.filter { $0 != "moveCursor" }.count > expected.filter { $0 != "moveCursor" }.count)
                    }
                    let result = score(play(scenario, personal, personalSession, salt: ""))
                    record.gesture.total += 1; if result.hit { record.gesture.hit += 1 }; if result.extra { record.gesture.extra += 1 }
                    var summary = gestureSummaries[scenario.name] ?? ScenarioSummary(name: scenario.name, kind: .positive, runs: 0, exact: 0, missed: 0, extra: 0)
                    summary.runs += 1; if result.hit { summary.exact += 1 } else { summary.missed += 1 }; if result.extra { summary.extra += 1 }
                    gestureSummaries[scenario.name] = summary
                    if !result.hit, failures.count < 40 { failures.append("\(user.id) · \(scenario.name): expected \(expected)") }
                    let shippedResult = score(play(scenario, shipped, shippedSession, salt: "-shipped"))
                    record.gestureDefault.total += 1; if shippedResult.hit { record.gestureDefault.hit += 1 }
                    if outcome.lighting != .office {
                        var plain = personal; plain.compensatesLighting = false
                        let plainResult = score(play(scenario, plain, personalSession, salt: "-nolight"))
                        record.gestureNoLight.total += 1; if plainResult.hit { record.gestureNoLight.hit += 1 }
                    }
                }
                runs.append(record)
            }
            progress?("\(user.id): " + runs.suffix(configuration.seeds).map { run in
                String(format: "setup %.0fs aim %.1f%% click %.1f%% jitter %@ latency %@ gestures %d/%d (shipped %d)", run.outcome.seconds,
                       (mean(run.aimErrors) ?? 0) * 100, (run.clickErrors.first ?? 0) * 100, run.jitterRef.map { String(format: "%.1f", $0) } ?? "-",
                       run.latencyMs.map { String(format: "%.0f", $0) } ?? "-", run.gesture.hit, run.gesture.total, run.gestureDefault.hit)
            }.joined(separator: " | "))
            _ = userIndex
        }

        // Ordinary behavior, played for hours with each person's own calibration and profile.
        var misfires = 0, ambientSeconds = 0.0
        var misfireNames: [String: Int] = [:]
        var cursorWakes = 0
        var wakeNames: [String: Int] = [:]
        let perUser = configuration.ambientHours * 3600 / Double(max(1, firstOutcomes.count))
        let weights = ScenarioSpec.day.map(\.weight), totalWeight = weights.reduce(0, +)
        for (user, outcome) in firstOutcomes {
            guard let calibration = outcome.calibration else { continue }
            var sensor = user.sensor
            sensor.lighting = outcome.lighting
            let personal = user.interaction(pose: outcome.profile)
            let replaySession = session(user, calibration, pinch: outcome.profile.pinchSensitivity)
            var chooser = SeededRandom(seed: BenchRunner.seed(scenario: "ambient", profile: user.id, index: 0))
            var spent = 0.0, n = 0
            while spent < perUser {
                var pick = chooser.int(0...(totalWeight - 1))
                var spec = ScenarioSpec.day[0].spec
                for entry in ScenarioSpec.day { if pick < entry.weight { spec = entry.spec; break }; pick -= entry.weight }
                let seed = BenchRunner.seed(scenario: spec.name, profile: user.id, index: n)
                n += 1
                let result = BenchRunner.run(spec, profile: sensor, seed: seed, smoothing: .smooth(.standard), replaySession: replaySession, interaction: personal)
                runCount += 1; frameMicros += result.frameMicroseconds
                spent += result.scenario.duration
                if result.observedKinds.contains(where: { $0 != "moveCursor" }) {
                    misfires += 1; misfireNames[spec.name, default: 0] += 1
                    if failures.count < 40 { failures.append("misfire · \(user.id) · \(spec.name) · seed \(seed): \(result.observedKinds)") }
                } else if !result.observedKinds.isEmpty {
                    cursorWakes += 1; wakeNames[spec.name, default: 0] += 1
                }
            }
            ambientSeconds += spent
            progress?("ambient \(user.id): \(n) runs")
        }
        let hours = ambientSeconds / 3600

        // Aggregate.
        func percentile(_ values: [Double], _ q: Double) -> Double? { Bench.percentile(values, q) }
        let finished = runs.filter { $0.outcome.completed }
        var metrics: [String: Double] = [:]
        func set(_ key: String, _ value: Double?) { if let value { metrics[key] = value } }
        func aggregate(_ subset: [UserRun], into metrics: inout [String: Double]) {
            let done = subset.filter { $0.outcome.completed }
            if !subset.isEmpty { metrics["setup_success_rate"] = Double(done.count) / Double(subset.count) }
            let total = done.map(\.outcome.seconds), active = done.map(\.outcome.activeSeconds)
            if let v = percentile(total, 0.5) { metrics["setup_seconds_p50"] = v }
            if let v = percentile(total, 0.95) { metrics["setup_seconds_p95"] = v }
            if let v = percentile(active, 0.95) { metrics["setup_active_seconds_p95"] = v }
            let aim = done.flatMap(\.aimErrors).map { $0 * 100 }
            if let v = mean(aim) { metrics["aim_error_pct_mean"] = v }
            if let v = percentile(aim, 0.95) { metrics["aim_error_pct_p95"] = v }
            let clicks = done.flatMap(\.clickErrors)
            if !clicks.isEmpty {
                metrics["click_hit_rate"] = Double(clicks.filter { $0 <= 0.015 }.count) / Double(clicks.count)
                if let v = percentile(clicks.map { $0 * 100 }, 0.95) { metrics["click_error_pct_p95"] = v }
            }
            let steady = done.filter { !$0.user.tremulous }
            if let v = percentile(steady.compactMap(\.latencyMs), 0.5) { metrics["latency_p50_ms"] = v }
            if let v = percentile(steady.compactMap(\.latencyMs), 0.95) { metrics["latency_p95_ms"] = v }
            if let v = mean(steady.compactMap(\.jitterRef)) { metrics["jitter_ref_px_mean"] = v }
            if let v = percentile(steady.compactMap(\.jitterRef), 0.95) { metrics["jitter_ref_px_p95"] = v }
            let shaky = done.filter(\.user.hasTremor)
            if let v = mean(shaky.compactMap(\.jitterRef)) { metrics["tremor_jitter_ref_px_mean"] = v }
            if let v = mean(shaky.compactMap(\.jitterOffRef)) { metrics["tremor_jitter_off_ref_px_mean"] = v }
            if let v = percentile(shaky.compactMap(\.latencyMs), 0.95) { metrics["tremor_latency_p95_ms"] = v }
            let hits = done.reduce(0) { $0 + $1.gesture.hit }, total_ = done.reduce(0) { $0 + $1.gesture.total }
            if total_ > 0 {
                metrics["gesture_hit_rate"] = Double(hits) / Double(total_)
                metrics["gesture_spurious_rate"] = Double(done.reduce(0) { $0 + $1.gesture.extra }) / Double(total_)
            }
            let shippedTotal = done.reduce(0) { $0 + $1.gestureDefault.total }
            if shippedTotal > 0 { metrics["gesture_hit_rate_default"] = Double(done.reduce(0) { $0 + $1.gestureDefault.hit }) / Double(shippedTotal) }
        }
        aggregate(runs, into: &metrics)

        let large = finished.filter { $0.outcome.targets > 4 }
        set("aim_error_large_pct_p95", percentile(large.flatMap(\.aimErrors).map { $0 * 100 }, 0.95))
        set("aim_error_large_fixed_pct_p95", percentile(large.flatMap(\.fixedAimErrors).map { $0 * 100 }, 0.95))
        let stiff = finished.filter { $0.user.sensor.flexibility != .typical }
        func rate(_ values: [(hit: Int, total: Int)]) -> Double? {
            let total = values.reduce(0) { $0 + $1.total }
            return total == 0 ? nil : Double(values.reduce(0) { $0 + $1.hit }) / Double(total)
        }
        set("gesture_hit_rate_stiff", rate(stiff.map { ($0.gesture.hit, $0.gesture.total) }))
        set("gesture_hit_rate_stiff_default", rate(stiff.map { ($0.gestureDefault.hit, $0.gestureDefault.total) }))
        let poor = finished.filter { $0.outcome.lighting != .office }
        set("gesture_hit_rate_poor_light", rate(poor.map { ($0.gesture.hit, $0.gesture.total) }))
        set("gesture_hit_rate_poor_light_off", rate(poor.map { ($0.gestureNoLight.hit, $0.gestureNoLight.total) }))
        set("one_handed_hit_rate", rate(finished.filter { $0.user.accessibility.oneHanded }.map { ($0.gesture.hit, $0.gesture.total) }))
        set("dwell_click_hit_rate", rate(finished.map { ($0.dwell.hit, $0.dwell.total) }))
        metrics["ambient_hours"] = hours
        if hours > 0 { metrics["misfires_per_hour"] = Double(misfires) / hours; metrics["cursor_wakes_per_hour"] = Double(cursorWakes) / hours }
        set("pipeline_frame_us_p99", percentile(frameMicros, 0.99))

        var segments: [SegmentSummary] = []
        var axes: [String: [String]] = [:]
        for run in runs { for (axis, value) in run.user.segments where !(axes[axis]?.contains(value) ?? false) { axes[axis, default: []].append(value) } }
        for axis in axes.keys.sorted() {
            for value in axes[axis]!.sorted() {
                let members = runs.filter { $0.user.segments.contains { $0.axis == axis && $0.value == value } }
                var m: [String: Double] = [:]
                aggregate(members, into: &m)
                segments.append(SegmentSummary(axis: axis, value: value, users: Set(members.map(\.user.id)).count, metrics: m))
            }
        }
        var summaries = gestureSummaries.values.sorted { $0.name < $1.name }
        summaries.append(ScenarioSummary(name: "ambient (ordinary desk behavior)", kind: .negative, runs: Int(hours * 3600 / 10), exact: Int(hours * 3600 / 10) - misfires, missed: 0, extra: misfires))
        progress?("misfires by scenario: \(misfireNames.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
        progress?("cursor wakes by scenario: \(wakeNames.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
        return Scorecard(mode: "universal", seedsPerProfile: configuration.seeds, profiles: configuration.users.map(\.id),
                         display: "per user", runs: runCount, metrics: metrics, scenarios: summaries, failures: failures, segments: segments)
    }
}

extension SyntheticUser {
    var hasTremor: Bool { tremulous }
}
