import Foundation
import Simulation
import Spatial

/// The spatial scorecard: numbers, the scenes they came from, and a Markdown report.
public struct SpatialScorecard: Codable, Equatable {
    public var version = 1
    public var seeds: Int
    public var noise: String
    public var runs: Int
    public var metrics: [String: Double]
    /// Per-scene pointing error p50 in degrees, Phase 0 mapping p50, calibration success, mode changes.
    public var scenes: [SceneSummary]
    public var failures: [String]

    public struct SceneSummary: Codable, Equatable {
        public var name: String
        public var runs: Int
        public var calibrated: Int
        public var errorDegreesP50: Double?
        public var errorDegreesP95: Double?
        public var baselineDegreesP50: Double?
        public var coverage: Double?
<<<<<<< HEAD
=======
        public var trackpadErrorDegreesP50: Double?
        public var trackpadAcquiredRate: Double?
>>>>>>> origin/capy/phase-4-any-screen
        public var modeChanges: [Int]
        public var expectedModeChanges: String
        public var flagged: Int
    }

    public func write(json url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public init(contentsOf url: URL) throws { self = try JSONDecoder().decode(SpatialScorecard.self, from: Data(contentsOf: url)) }

    public init(seeds: Int, noise: String, runs: Int, metrics: [String: Double], scenes: [SceneSummary], failures: [String]) {
        self.seeds = seeds; self.noise = noise; self.runs = runs; self.metrics = metrics; self.scenes = scenes; self.failures = failures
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

public struct SpatialMetric {
    public let key: String
    public let label: String
    public let unit: String
    public let direction: Direction
    public let digits: Int
}

public enum SpatialMetrics {
    public static let all: [SpatialMetric] = [
        .init(key: "pointing_error_deg_p50", label: "Pointing error at the eye, p50 (after calibration)", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "pointing_error_deg_p95", label: "Pointing error at the eye, p95", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "pointing_error_px_p50", label: "Pointing error on screen, p50", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "pointing_error_px_p95", label: "Pointing error on screen, p95", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "pointing_error_deg_p50_at_seat", label: "Pointing error p50, at the calibration seat", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "pointing_error_deg_p50_after_move", label: "Pointing error p50, after chair moves", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "pointing_error_deg_p95_after_move", label: "Pointing error p95, after chair moves", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "phase0_error_deg_p50_at_seat", label: "Phase 0 four-point mapping p50, at the calibration seat", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "phase0_error_deg_p50_after_move", label: "Phase 0 four-point mapping p50, after chair moves", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "phase0_error_deg_p95_after_move", label: "Phase 0 four-point mapping p95, after chair moves", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "phase0_error_px_p50_after_move", label: "Phase 0 four-point mapping p50 on screen, after chair moves", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "face_lost_error_deg_p50", label: "Pointing error p50 while the face is lost (2D fallback)", unit: "°", direction: .lowerIsBetter, digits: 2),
<<<<<<< HEAD
        .init(key: "aim_coverage", label: "Hold frames with a cursor (hand in view, mode absolute)", unit: "fraction", direction: .higherIsBetter, digits: 3),
=======
        .init(key: "aim_coverage", label: "Hold frames with a cursor (hand in view)", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "trackpad_error_deg_p50", label: "Air trackpad: cursor off target once the user holds, p50", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "trackpad_error_deg_p95", label: "Air trackpad: cursor off target once the user holds, p95", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "trackpad_acquired_rate", label: "Air trackpad: targets reached within 1° in 2 s", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "trackpad_acquisition_s_p50", label: "Air trackpad: time to reach a target, p50", unit: "s", direction: .lowerIsBetter, digits: 2),
>>>>>>> origin/capy/phase-4-any-screen
        .init(key: "calibration_success_rate", label: "Calibrations that solved", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "calibration_residual_deg_p50", label: "Calibration residual p50", unit: "°", direction: .lowerIsBetter, digits: 2),
        .init(key: "outlier_recall", label: "Mis-aimed calibration targets rejected", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "false_rejection_rate", label: "Good calibration samples rejected", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "mode_flicker_extra_changes", label: "Mode changes beyond what the scene calls for", unit: "count", direction: .lowerIsBetter, digits: 0),
        .init(key: "mode_runs_mismatched", label: "Runs whose mode changes differ from the script", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "transition_jump_px_max", label: "Cursor jump at a mode change, max (what the user sees)", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "transition_jump_px_p95", label: "Cursor jump at a mode change, p95", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "transition_raw_jump_px_max", label: "Pointer step at a mode change before smoothing, max", unit: "pt", direction: .lowerIsBetter, digits: 1),
        .init(key: "transition_unhandled_px_p95", label: "Jump the handoff absorbed, p95", unit: "pt", direction: .lowerIsBetter, digits: 1),
<<<<<<< HEAD
        .init(key: "hud_angle_error_pct_p95", label: "HUD visual angle off target, p95, viewing-angle sizing", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_angle_error_pct_max", label: "HUD visual angle off target, max", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_fixed_angle_error_pct_p95", label: "HUD visual angle off target, p95, fixed point size (before)", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_clamped_fraction", label: "HUD frames at the legibility clamp", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "recalibration_true_positive_rate", label: "Knocked-camera runs that asked to recalibrate", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "recalibration_false_positive_rate", label: "Other runs that asked to recalibrate", unit: "fraction", direction: .lowerIsBetter, digits: 3),
=======
        .init(key: "hud_sizing_error_pct_max", label: "HUD sizing math, 10–120 in at the true distance, worst unclamped pair", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_sizing_clamped_pairs", label: "HUD sizing math, screen/distance pairs at the legibility clamp", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "hud_angle_error_pct_p95", label: "HUD visual angle off target end to end, p95, screens of reported size", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_angle_error_pct_max", label: "HUD visual angle off target end to end, max, screens of reported size", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_estimated_size_angle_error_pct_p95", label: "HUD visual angle off target end to end, p95, screens of estimated size", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_fixed_angle_error_pct_p95", label: "HUD visual angle off target, p95, fixed point size (before)", unit: "%", direction: .lowerIsBetter, digits: 1),
        .init(key: "hud_clamped_fraction", label: "HUD frames at the legibility clamp, end to end", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "recalibration_true_positive_rate", label: "Knocked-camera runs that asked to recalibrate", unit: "fraction", direction: .higherIsBetter, digits: 3),
        .init(key: "recalibration_false_positive_rate", label: "Runs pointing within 1.5° (p50) that asked to recalibrate", unit: "fraction", direction: .lowerIsBetter, digits: 3),
        .init(key: "recalibration_off_target_rate", label: "Runs pointing worse than 1.5° (p50) that asked to recalibrate", unit: "fraction", direction: .higherIsBetter, digits: 3),
>>>>>>> origin/capy/phase-4-any-screen
        .init(key: "face_latency_added_ms_p50", label: "Hand latency added by face tracking, p50 (throttled)", unit: "ms", direction: .lowerIsBetter, digits: 2),
        .init(key: "face_latency_added_ms_p95", label: "Hand latency added by face tracking, p95 (throttled)", unit: "ms", direction: .lowerIsBetter, digits: 2),
        .init(key: "face_naive_latency_added_ms_p95", label: "Hand latency added, p95, face on every frame before delivery", unit: "ms", direction: .lowerIsBetter, digits: 2),
        .init(key: "face_rate_hz_min", label: "Face tracking rate, worst profile (throttled)", unit: "Hz", direction: .higherIsBetter, digits: 1)
    ]
}

public enum SpatialBench {
    static func quantile(_ values: [Double], _ q: Double) -> Double? { LinearAlgebra.quantile(values, q) }

<<<<<<< HEAD
=======
    public struct SizingPair: Equatable {
        public var name: String
        public var distanceMM: Double
        public var idealScale: Double
        public var scale: Double
        public var errorPercent: Double
        /// Why the scale is not the ideal one, when it is clamped.
        public var clamp: String?
    }

    /// The HUD's sizing math alone, from a 10-inch notebook to a 120-inch projected image, each across the distances
    /// it is used from, with the true viewing distance and density held for 5 s at 30 Hz so the smoothing settles:
    /// the visual angle the HUD ends up at against the design angle.
    public static func hudSizingSweep() -> [SizingPair] {
        let screens: [(name: String, inches: Double, aspect: (Double, Double), points: Double, near: Double, far: Double)] = [
            ("10\" notebook", 10, (16, 10), 1280, 300, 700), ("13.6\" MacBook Air", 13.6, (16, 10), 1470, 350, 800),
            ("16\" MacBook Pro", 16.2, (16, 10), 1728, 350, 800), ("24\" 4.5K", 24, (16, 9), 2240, 450, 1000),
            ("27\" 1440p", 27, (16, 9), 2560, 500, 1100), ("32\" 4K at 1440p", 32, (16, 9), 2560, 600, 1300),
            ("43\" TV", 43, (16, 9), 1920, 900, 2500), ("55\" TV", 55, (16, 9), 1920, 1200, 3500),
            ("65\" TV", 65, (16, 9), 1920, 1500, 4000), ("85\" TV", 85, (16, 9), 1920, 1800, 4500),
            ("100\" projector", 100, (16, 9), 1920, 2000, 5000), ("120\" projector", 120, (16, 9), 1920, 2500, 6000)
        ]
        let configuration = ViewingAngleSizing.Configuration.standard
        let design = ViewingAngleSizing.degrees(points: 100, distanceMM: configuration.referenceDistanceMM,
                                                millimetresPerPoint: configuration.referenceMillimetresPerPoint)
        return screens.flatMap { screen -> [SizingPair] in
            let widthMM = screen.inches * 25.4 * screen.aspect.0 / hypot(screen.aspect.0, screen.aspect.1)
            let millimetresPerPoint = widthMM / screen.points
            return (0..<5).map { step -> SizingPair in
                let distance = screen.near * pow(screen.far / screen.near, Double(step) / 4)
                var sizer = ViewingAngleSizing()
                for frame in 0..<150 { sizer.update(distanceMM: distance, millimetresPerPoint: millimetresPerPoint, at: Double(frame) / 30) }
                let ideal = sizer.idealScale(distanceMM: distance, millimetresPerPoint: millimetresPerPoint)
                let shown = ViewingAngleSizing.degrees(points: 100 * sizer.scale, distanceMM: distance, millimetresPerPoint: millimetresPerPoint)
                let clamp = ideal < configuration.minimumScale
                    ? String(format: "design size would be %.1f pt, under the %.0f pt legibility floor", configuration.designFontPoints * ideal, configuration.minimumFontPoints)
                    : ideal > configuration.maximumScale ? String(format: "%.1f× the design size, over the %.0f× cap", ideal, configuration.maximumScale) : nil
                return SizingPair(name: screen.name, distanceMM: distance, idealScale: ideal, scale: sizer.scale,
                                  errorPercent: (shown / design - 1) * 100, clamp: clamp)
            }
        }
    }

>>>>>>> origin/capy/phase-4-any-screen
    public static func run(seeds: Int, scenes: [SpatialScene] = SceneLibrary.all, noise: SpatialNoise = .typical, noiseName: String = "typical",
                           progress: ((String) -> Void)? = nil) -> SpatialScorecard {
        var results: [SpatialRunResult] = []
        for scene in scenes {
            for index in 0..<seeds {
                let r = SpatialRunner.run(scene, seed: SpatialRunner.seed(scene: scene.name, index: index), noise: noise)
<<<<<<< HEAD
                progress?(String(format: "%@ #%d: %@ p50 %.2f° modes %d", scene.name, index, r.calibrationFailure ?? "ok",
                                 quantile(r.holds.map(\.errorDegrees), 0.5) ?? .nan, r.modeChanges))
=======
                progress?(String(format: "%@ #%d: %@ p50 %.2f° modes %d%@", scene.name, index, r.calibrationFailure ?? "ok",
                                 quantile(r.holds.map(\.errorDegrees), 0.5) ?? .nan, r.modeChanges,
                                 r.recalibrationReason.map { " recalibrate: \($0)" } ?? ""))
>>>>>>> origin/capy/phase-4-any-screen
                results.append(r)
            }
        }
        return summarize(results, seeds: seeds, noiseName: noiseName)
    }

    public static func summarize(_ results: [SpatialRunResult], seeds: Int, noiseName: String) -> SpatialScorecard {
        var m: [String: Double] = [:]
        func set(_ key: String, _ value: Double?) { if let value, value.isFinite { m[key] = value } }
        let holds = results.flatMap(\.holds)
        let absolute = holds.filter { $0.mode == .ray }
        set("pointing_error_deg_p50", quantile(absolute.map(\.errorDegrees), 0.5))
        set("pointing_error_deg_p95", quantile(absolute.map(\.errorDegrees), 0.95))
        set("pointing_error_px_p50", quantile(absolute.map(\.errorPoints), 0.5))
        set("pointing_error_px_p95", quantile(absolute.map(\.errorPoints), 0.95))
        set("pointing_error_deg_p50_at_seat", quantile(absolute.filter { !$0.afterMove }.map(\.errorDegrees), 0.5))
        set("pointing_error_deg_p50_after_move", quantile(absolute.filter(\.afterMove).map(\.errorDegrees), 0.5))
        set("pointing_error_deg_p95_after_move", quantile(absolute.filter(\.afterMove).map(\.errorDegrees), 0.95))
        set("phase0_error_deg_p50_at_seat", quantile(holds.filter { !$0.afterMove }.compactMap(\.baselineDegrees), 0.5))
        set("phase0_error_deg_p50_after_move", quantile(holds.filter(\.afterMove).compactMap(\.baselineDegrees), 0.5))
        set("phase0_error_deg_p95_after_move", quantile(holds.filter(\.afterMove).compactMap(\.baselineDegrees), 0.95))
        set("phase0_error_px_p50_after_move", quantile(holds.filter(\.afterMove).compactMap(\.baselinePoints), 0.5))
        set("face_lost_error_deg_p50", quantile(holds.filter { $0.mode == .fallback }.map(\.errorDegrees), 0.5))
<<<<<<< HEAD
=======
        let trackpad = results.flatMap(\.trackpadErrors), acquisitions = results.flatMap(\.trackpadAcquisition)
        set("trackpad_error_deg_p50", quantile(trackpad, 0.5))
        set("trackpad_error_deg_p95", quantile(trackpad, 0.95))
        set("trackpad_acquired_rate", acquisitions.isEmpty ? nil : Double(acquisitions.compactMap { $0 }.count) / Double(acquisitions.count))
        set("trackpad_acquisition_s_p50", quantile(acquisitions.compactMap { $0 }, 0.5))
>>>>>>> origin/capy/phase-4-any-screen
        let holdFrames = results.map(\.holdFrames).reduce(0, +)
        set("aim_coverage", holdFrames > 0 ? Double(results.map(\.holdFramesWithCursor).reduce(0, +)) / Double(holdFrames) : nil)
        set("calibration_success_rate", Double(results.filter(\.calibrated).count) / Double(max(1, results.count)))
        set("calibration_residual_deg_p50", quantile(results.compactMap(\.calibrationResidualDegrees), 0.5))
        let injected = results.map(\.injectedOutliers).reduce(0, +), good = results.map { $0.capturedSamples - $0.injectedOutliers }.reduce(0, +)
        set("outlier_recall", injected > 0 ? Double(results.map(\.caughtOutliers).reduce(0, +)) / Double(injected) : nil)
        set("false_rejection_rate", good > 0 ? Double(results.map(\.falseRejections).reduce(0, +)) / Double(good) : nil)
        let calibrated = results.filter(\.calibrated)
        let extra = calibrated.map { r in max(0, r.modeChanges - r.expectedModeChanges.upperBound) + max(0, r.expectedModeChanges.lowerBound - r.modeChanges) }
        set("mode_flicker_extra_changes", Double(extra.reduce(0, +)))
        set("mode_runs_mismatched", Double(extra.filter { $0 > 0 }.count) / Double(max(1, calibrated.count)))
        let transitions = results.flatMap(\.transitions)
        set("transition_jump_px_max", transitions.map(\.jumpPoints).max() ?? 0)
        set("transition_jump_px_p95", quantile(transitions.map(\.jumpPoints), 0.95) ?? 0)
        set("transition_raw_jump_px_max", transitions.map(\.rawJumpPoints).max() ?? 0)
        set("transition_unhandled_px_p95", quantile(transitions.map(\.unhandledPoints), 0.95) ?? 0)
<<<<<<< HEAD
        let hud = results.flatMap(\.hudErrors).map { abs($0) * 100 }, fixed = results.flatMap(\.hudFixedErrors).map { abs($0) * 100 }
        set("hud_angle_error_pct_p95", quantile(hud, 0.95))
        set("hud_angle_error_pct_max", hud.max())
        set("hud_fixed_angle_error_pct_p95", quantile(fixed, 0.95))
        set("hud_clamped_fraction", hud.isEmpty ? nil : Double(results.map(\.hudClampedFrames).reduce(0, +)) / Double(hud.count))
        let positives = calibrated.filter(\.invalidatesCalibration), negatives = calibrated.filter { !$0.invalidatesCalibration }
        set("recalibration_true_positive_rate", positives.isEmpty ? nil : Double(positives.filter(\.recalibrationFlagged).count) / Double(positives.count))
        set("recalibration_false_positive_rate", negatives.isEmpty ? nil : Double(negatives.filter(\.recalibrationFlagged).count) / Double(negatives.count))
=======
        let sweep = hudSizingSweep()
        set("hud_sizing_error_pct_max", sweep.filter { $0.clamp == nil }.map { abs($0.errorPercent) }.max())
        set("hud_sizing_clamped_pairs", Double(sweep.filter { $0.clamp != nil }.count) / Double(sweep.count))
        let hud = results.flatMap(\.hudErrors).map { abs($0) * 100 }, guessed = results.flatMap(\.hudEstimatedSizeErrors).map { abs($0) * 100 }
        let fixed = results.flatMap(\.hudFixedErrors).map { abs($0) * 100 }
        set("hud_angle_error_pct_p95", quantile(hud, 0.95))
        set("hud_angle_error_pct_max", hud.max())
        set("hud_estimated_size_angle_error_pct_p95", quantile(guessed, 0.95))
        set("hud_fixed_angle_error_pct_p95", quantile(fixed, 0.95))
        set("hud_clamped_fraction", fixed.isEmpty ? nil : Double(results.map(\.hudClampedFrames).reduce(0, +)) / Double(fixed.count))
        func pointsWell(_ r: SpatialRunResult) -> Bool { (quantile(r.holds.filter { $0.mode == .ray }.map(\.errorDegrees), 0.5) ?? 0) <= 1.5 }
        let positives = calibrated.filter(\.invalidatesCalibration), others = calibrated.filter { !$0.invalidatesCalibration }
        let negatives = others.filter(pointsWell), offTarget = others.filter { !pointsWell($0) }
        func flaggedShare(_ runs: [SpatialRunResult]) -> Double? { runs.isEmpty ? nil : Double(runs.filter(\.recalibrationFlagged).count) / Double(runs.count) }
        set("recalibration_true_positive_rate", flaggedShare(positives))
        set("recalibration_false_positive_rate", flaggedShare(negatives))
        set("recalibration_off_target_rate", flaggedShare(offTarget))
>>>>>>> origin/capy/phase-4-any-screen

        var added50: [Double] = [], added95: [Double] = [], naive95: [Double] = [], rates: [Double] = []
        for (i, profile) in ThrottleProfile.standard.enumerated() {
            for s in 0..<max(1, seeds) {
                let seed = UInt64(1000 * i + s)
                let reference = ThrottleBench.run(.none, profile: profile, seed: seed)
                let ours = ThrottleBench.run(.throttled, profile: profile, seed: seed)
                let naive = ThrottleBench.run(.everyFrameBeforeDelivery, profile: profile, seed: seed)
                added50.append((quantile(ours.latencies, 0.5) ?? 0) - (quantile(reference.latencies, 0.5) ?? 0))
                added95.append((quantile(ours.latencies, 0.95) ?? 0) - (quantile(reference.latencies, 0.95) ?? 0))
                naive95.append((quantile(naive.latencies, 0.95) ?? 0) - (quantile(reference.latencies, 0.95) ?? 0))
                rates.append(ours.faceRate)
            }
        }
        set("face_latency_added_ms_p50", added50.max())
        set("face_latency_added_ms_p95", added95.max())
        set("face_naive_latency_added_ms_p95", naive95.max())
        set("face_rate_hz_min", rates.min())

        let byScene = Dictionary(grouping: results, by: \.scene)
        let order = results.map(\.scene).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let scenes = order.map { name -> SpatialScorecard.SceneSummary in
            let runs = byScene[name]!
            let sceneHolds = runs.flatMap(\.holds).filter { $0.mode == .ray }
            let frames = runs.map(\.holdFrames).reduce(0, +)
            let range = runs[0].expectedModeChanges
<<<<<<< HEAD
=======
            let acquisitions = runs.flatMap(\.trackpadAcquisition)
            set("scene_pointing_error_deg_p50.\(name)", quantile(sceneHolds.map(\.errorDegrees), 0.5))
            set("scene_trackpad_error_deg_p50.\(name)", quantile(runs.flatMap(\.trackpadErrors), 0.5))
>>>>>>> origin/capy/phase-4-any-screen
            return .init(name: name, runs: runs.count, calibrated: runs.filter(\.calibrated).count,
                         errorDegreesP50: quantile(sceneHolds.map(\.errorDegrees), 0.5), errorDegreesP95: quantile(sceneHolds.map(\.errorDegrees), 0.95),
                         baselineDegreesP50: quantile(runs.flatMap(\.holds).filter(\.afterMove).compactMap(\.baselineDegrees), 0.5),
                         coverage: frames > 0 ? Double(runs.map(\.holdFramesWithCursor).reduce(0, +)) / Double(frames) : nil,
<<<<<<< HEAD
=======
                         trackpadErrorDegreesP50: quantile(runs.flatMap(\.trackpadErrors), 0.5),
                         trackpadAcquiredRate: acquisitions.isEmpty ? nil : Double(acquisitions.compactMap { $0 }.count) / Double(acquisitions.count),
>>>>>>> origin/capy/phase-4-any-screen
                         modeChanges: runs.map(\.modeChanges),
                         expectedModeChanges: range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)",
                         flagged: runs.filter(\.recalibrationFlagged).count)
        }
        let failures = results.compactMap { r in r.calibrationFailure.map { "\(r.scene) seed \(r.seed): calibration \($0)" } }
        return SpatialScorecard(seeds: seeds, noise: noiseName, runs: results.count, metrics: m, scenes: scenes, failures: Array(failures.prefix(20)))
    }

    public static func markdown(_ card: SpatialScorecard, thresholds: Thresholds? = nil) -> String {
        var lines = ["# Tony Stark spatial scorecard", "",
                     "\(card.runs) runs · \(card.seeds) seeds × \(card.scenes.count) scenes · noise **\(card.noise)** · pointing measured on holds, after the Phase 1 cursor smoother", ""]
        lines.append(thresholds == nil ? "| Metric | Value | Unit |" : "| Metric | Value | Limit | Unit |")
        lines.append(thresholds == nil ? "| --- | ---: | --- |" : "| --- | ---: | ---: | --- |")
        for metric in SpatialMetrics.all {
            guard let value = card.metrics[metric.key] else { continue }
            func f(_ v: Double) -> String { String(format: "%.\(metric.digits)f", v) }
            var row = "| \(metric.label) | \(f(value)) | "
            if let thresholds {
                let limit = thresholds.metrics[metric.key]
                row += limit?.max.map { "≤ \(f($0))" } ?? limit?.min.map { "≥ \(f($0))" } ?? "–"
                row += " | "
            }
            lines.append(row + metric.unit + " |")
        }
<<<<<<< HEAD
        lines += ["", "## Scenes", "", "| Scene | Runs | Calibrated | p50 ° | p95 ° | Phase 0 p50 ° after moves | Coverage | Mode changes (expected) | Recalibration asked |",
                  "| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: |"]
        func f(_ v: Double?, _ digits: Int = 2) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "–" }
        for s in card.scenes {
            lines.append("| \(s.name) | \(s.runs) | \(s.calibrated) | \(f(s.errorDegreesP50)) | \(f(s.errorDegreesP95)) | \(f(s.baselineDegreesP50)) | \(f(s.coverage, 3)) | \(s.modeChanges.map(String.init).joined(separator: " ")) (\(s.expectedModeChanges)) | \(s.flagged) |")
=======
        lines += ["", "## Scenes", "", "| Scene | Runs | Calibrated | Ray p50 ° | Ray p95 ° | Phase 0 p50 ° after moves | Trackpad p50 ° | Trackpad reached | Coverage | Mode changes (expected) | Recalibration asked |",
                  "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: |"]
        func f(_ v: Double?, _ digits: Int = 2) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "–" }
        for s in card.scenes {
            lines.append("| \(s.name) | \(s.runs) | \(s.calibrated) | \(f(s.errorDegreesP50)) | \(f(s.errorDegreesP95)) | \(f(s.baselineDegreesP50)) | \(f(s.trackpadErrorDegreesP50)) | \(f(s.trackpadAcquiredRate, 3)) | \(f(s.coverage, 3)) | \(s.modeChanges.map(String.init).joined(separator: " ")) (\(s.expectedModeChanges)) | \(s.flagged) |")
        }
        let clamped = hudSizingSweep().filter { $0.clamp != nil }
        if !clamped.isEmpty {
            lines += ["", "## HUD sizing pairs at the legibility clamp", "", "| Screen | Distance | HUD angle vs design | Why |", "| --- | ---: | ---: | --- |"]
            lines += clamped.map { String(format: "| %@ | %.0f mm | %+.0f%% | %@ |", $0.name, $0.distanceMM, $0.errorPercent, $0.clamp!) }
>>>>>>> origin/capy/phase-4-any-screen
        }
        if !card.failures.isEmpty {
            lines += ["", "## Calibrations that failed", ""] + card.failures.map { "- \($0)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The command line: `--seeds N --out DIR --thresholds FILE --noise typical|noisy --scene SUBSTRING --quiet`. With `--suite all`
    /// the hand thresholds keep `--thresholds` and these come from `--spatial-thresholds`. Returns the exit code.
    public static func main(arguments: [String]) -> Int32 {
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let seeds = option("--seeds").flatMap(Int.init) ?? 3
        let out = URL(fileURLWithPath: option("--out") ?? "bench-results")
        let quiet = arguments.contains("--quiet")
        let noisy = option("--noise") == "noisy"
        let scenes = option("--scene").map { filter in SceneLibrary.all.filter { $0.name.contains(filter) } } ?? SceneLibrary.all
        let card = run(seeds: seeds, scenes: scenes, noise: noisy ? .noisy : .typical, noiseName: noisy ? "noisy" : "typical") { line in
            if !quiet { print(line) }
        }
        let path = option("--spatial-thresholds") ?? (option("--suite") == "all" ? nil : option("--thresholds"))
        let thresholds = path.flatMap { try? Thresholds(contentsOf: URL(fileURLWithPath: $0)) }
        if let path, thresholds == nil {
            FileHandle.standardError.write(Data("could not read \(path)\n".utf8)); return 2
        }
        let report = markdown(card, thresholds: thresholds)
        do {
            try card.write(json: out.appendingPathComponent("spatial.json"))
            try report.write(to: out.appendingPathComponent("spatial.md"), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8)); return 2
        }
        print(report)
        guard let thresholds else { return 0 }
        let violations = card.violations(thresholds)
        for v in violations { FileHandle.standardError.write(Data("REGRESSION \(v)\n".utf8)) }
        if violations.isEmpty { print("All \(thresholds.metrics.count) spatial thresholds met.") }
        return violations.isEmpty ? 0 : 1
    }
}
