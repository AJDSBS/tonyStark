import Foundation
import Hologram
import Plugins
import Simulation

/// The hologram and plugin scorecard (`tonystark-bench --suite hologram`).
public enum HologramBench {
    public static func run(seeds: Int, progress: ((String) -> Void)? = nil) -> HologramScorecard {
        var card = HologramScorecard(seeds: seeds)
        func set(_ key: String, _ value: Double?) { if let value, value.isFinite { card.metrics[key] = value } }
        func f(_ value: Double?, _ digits: Int = 1) -> String { value.map { String(format: "%.\(digits)f", $0) } ?? "–" }

        progress?("angular size")
        let angles = HudBench.angles(seeds: seeds)
        set("hud_angle_error_pct_p50", Stats.percentile(angles.errors, 0.5))
        set("hud_angle_error_pct_p95", Stats.percentile(angles.errors, 0.95))
        set("hud_angle_error_pct_p95_unclamped", Stats.percentile(angles.unclamped, 0.95))
        set("hud_angle_error_pct_max_unclamped", angles.unclamped.max())
        set("hud_fixed_angle_error_pct_p95", Stats.percentile(angles.fixed, 0.95))
        set("hud_clamped_fraction", Double(angles.clampedFrames) / Double(max(1, angles.evaluations)))
        card.tables.append(.init(title: "Visual angle error by element (p50 / p95, %)", header: ["Element", "Design angle", "p50", "p95", "Max"],
            rows: HudBench.elements.map { element in
                let errors = angles.byElement[element.name] ?? []
                return [element.name, String(format: "%.2f°", element.degrees), f(Stats.percentile(errors, 0.5)), f(Stats.percentile(errors, 0.95)), f(errors.max())]
            }))
        card.tables.append(.init(title: "Visual angle error by display (p50 / p95, %)", header: ["Display", "Distances viewed", "p50", "p95", "Max"],
            rows: ViewingCase.all.map { viewing in
                let errors = angles.byCase[viewing.name] ?? []
                return [viewing.name, "\(Int(viewing.waypointsMM.min()!)) to \(Int(viewing.waypointsMM.max()!)) mm", f(Stats.percentile(errors, 0.5)), f(Stats.percentile(errors, 0.95)), f(errors.max())]
            }))

        progress?("radial geometry")
        let radial = HudBench.radial(seeds: seeds)
        set("radial_hit_agreement", radial.agreement)
        set("radial_geometry_error_deg_max", radial.centreError)

        progress?("frame cost and scene build")
        let frames = HudBench.frames(buildSamples: 1500 * max(1, seeds))
        set("scene_build_us_p50", Stats.percentile(frames.buildMicroseconds, 0.5))
        set("scene_build_us_p99", Stats.percentile(frames.buildMicroseconds, 0.99))
        set("scene_elements_max", Double(frames.elements))
        set("frame_draw_calls_max", Double(frames.cost.drawCalls))
        set("frame_vertices_max", Double(frames.cost.vertices))
        set("frame_overdraw_max", frames.cost.overdraw)
        set("frame_estimated_ms_max", frames.cost.estimatedMilliseconds)
        set("frame_budget_fraction_max", frames.fraction)
        set("idle_scene_empty", HudBench.idleness())
        card.tables.append(.init(title: "Frame-cost model per display (base M1 budget: 8 ms of 16.7, 16 draw calls, 120k vertices, 3× overdraw)",
                                 header: ["Display", "Scene", "Elements", "Draw calls", "Vertices", "Overdraw", "Modelled ms", "Budget used"], rows: frames.rows))

        progress?("sound")
        let cues = AudioBench.cues()
        set("cue_peak_max", Double(cues.peakMax)); set("cue_clipped_samples", Double(cues.clipped)); set("cue_clicks", Double(cues.clicks))
        set("cue_distinct_min", cues.leastDistinct.distance); set("cue_pitch_error_pct_max", cues.pitchErrorMax)
        let latency = AudioBench.latency(seeds: seeds)
        set("cue_latency_ms_p99", Stats.percentile(latency.milliseconds, 0.99)); set("cue_latency_ms_max", latency.milliseconds.max())
        let storm = AudioBench.storm(seeds: seeds)
        set("cue_starts_per_second_max", Double(storm.startsPerSecondMax)); set("cue_voices_max", Double(storm.voicesMax)); set("cue_storm_peak_max", Double(storm.peakMax))
        let panel = AudioBench.panelRate()
        set("panel_sample_rate_hz_max", panel.hz); set("panel_history_kib", panel.kib)
        card.tables.append(.init(title: "Cues (least distinct pair: \(cues.leastDistinct.pair))", header: ["Cue", "Duration ms", "Peak", "Dominant Hz", "Centroid Hz", "Clicks", "Clipped"],
            rows: cues.reports.map { [$0.name, String(format: "%.0f", $0.duration * 1000), String(format: "%.3f", $0.peak), String(format: "%.0f", $0.dominantHz), String(format: "%.0f", $0.centroidHz), "\($0.clicks)", "\($0.clippedSamples)"] }))
        card.tables.append(.init(title: "Event storm through the cue scheduler", header: ["Requests", "Played", "Starts in worst second", "Voices at most", "Peak"],
            rows: [["\(storm.requests)", "\(storm.played)", "\(storm.startsPerSecondMax)", "\(storm.voicesMax)", String(format: "%.3f", storm.peakMax)]]))

        progress?("plugins")
        let registry = PluginRegistry()
        PluginBench.makeInProcess(registry: registry)
        let costs = PluginBench.dispatchCosts(host: PluginHost(registry: registry))
        let isolation = PluginBench.isolation()
        let validation = PluginBench.validation()
        set("plugin_dispatch_us_p99", Stats.percentile(costs.dispatch, 0.99))
        set("plugin_passthrough_us_p99", Stats.percentile(costs.passthrough, 0.99)); set("plugin_baseline_us_p99", Stats.percentile(costs.baseline, 0.99))
        set("plugin_passthrough_us_p99_under_load", Stats.percentile(isolation.passthroughMicroseconds, 0.99))
        set("plugin_isolation_rate", Double(isolation.passed) / Double(max(1, isolation.total)))
        set("manifest_validation_rate", Double(validation.rejected) / Double(max(1, validation.total)))
        set("manifest_false_rejection_rate", Double(validation.falseRejections) / Double(max(1, validation.validTotal)))
        card.failures += isolation.failures
        card.tables.append(.init(title: "Hostile plugins (a healthy plugin and 1000s of other commands run alongside each)", header: ["Plugin", "Result", "Reported as", "Dispatch µs", "Worst pass-through µs", "Commands passed through"], rows: isolation.rows))
        let reservedRows = validation.rows.filter { $0[0].hasPrefix("command id ") || $0[0].hasPrefix("plugin id ") }
        card.tables.append(.init(title: "Manifest validation (\(reservedRows.count) built-in and grammar name collisions, all \(reservedRows.allSatisfy { $0[1] == "rejected" } ? "rejected" : "NOT all rejected"), listed once)",
                                 header: ["Case", "Result"], rows: validation.rows.filter { !reservedRows.contains($0) }))

        progress?("stress")
        let stress = StressBench.run(seeds: seeds)
        set("stress_events", Double(stress.events)); set("stress_frame_us_p99", Stats.percentile(stress.frameMicroseconds, 0.99)); set("stress_frame_us_max", stress.frameMicroseconds.max())
        set("stress_elements_max", Double(stress.elementsMax)); set("stress_returns_to_idle", stress.returnsToIdle ? 1 : 0)
        set("stress_plugin_ignored_fraction", Double(stress.pluginIgnored) / Double(max(1, stress.pluginRequests)))
        card.tables.append(.init(title: "Stress stream (120 Hz frames)", header: ["Events", "Frames", "Cue requests", "Cues started", "Plugin commands", "Refused"],
                                 rows: [["\(stress.events)", "\(stress.frames)", "\(stress.cuesRequested)", "\(stress.starts)", "\(stress.pluginRequests)", "\(stress.pluginIgnored)"]]))
        return card
    }

    /// Runs the suite, writes hologram.json and hologram.md to --out, and returns the process exit status. Options: `--seeds N`,
    /// `--out DIR`, `--hologram-thresholds FILE`, `--quiet`.
    public static func main(arguments: [String]) -> Int32 {
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let seeds = option("--seeds").flatMap(Int.init) ?? 3
        let out = URL(fileURLWithPath: option("--out") ?? "bench-results")
        let quiet = arguments.contains("--quiet")
        let thresholdsPath = option("--hologram-thresholds")
        let thresholds = thresholdsPath.flatMap { try? Thresholds(contentsOf: URL(fileURLWithPath: $0)) }
        if let thresholdsPath, thresholds == nil {
            FileHandle.standardError.write(Data("could not read \(thresholdsPath)\n".utf8)); return 2
        }
        let card = run(seeds: seeds) { if !quiet { print($0) } }
        let report = card.markdown(thresholds: thresholds)
        do {
            try card.write(json: out.appendingPathComponent("hologram.json"))
            try report.write(to: out.appendingPathComponent("hologram.md"), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8)); return 2
        }
        print(report)
        guard let thresholds else { return card.failures.isEmpty ? 0 : 1 }
        let violations = card.violations(thresholds)
        for violation in violations { FileHandle.standardError.write(Data("REGRESSION \(violation)\n".utf8)) }
        if violations.isEmpty { print("All \(thresholds.metrics.count) hologram thresholds met.") }
        return violations.isEmpty ? 0 : 1
    }
}
