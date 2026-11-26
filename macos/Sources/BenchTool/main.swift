import Foundation
import Gestures
import Intent
import Onboarding
import Perception
import Simulation
import HologramSimulation
import SpatialSimulation
import StarkSimulation
import VoiceSimulation

// Usage: tonystark-bench [--seeds N] [--mode NAME] [--out DIR] [--thresholds FILE] [--baseline FILE]
//                        [--smoothing legacy|smooth] [--tune key=value,...] [--profiles ideal|noisy] [--scenario SUBSTRING] [--quiet]
// Plays every synthetic scenario through Perception, Gestures and Intent with a simulated
// cursor and writes scorecard.json and scorecard.md to DIR. Exits 1 when a committed
// threshold is violated.

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
// --suite hand|spatial|all (default hand): spatial is the any-screen scorecard in Sources/SpatialSimulation.
let suite = option("--suite") ?? "hand"
// --suite stark runs the Stark-gesture card (Sources/StarkSimulation); --suite hologram the HUD and plugin card
// (Sources/HologramSimulation). Each reads its own thresholds: --stark-thresholds, --hologram-thresholds.
let suites: [(name: String, run: ([String]) -> Int32)] = [
    ("spatial", SpatialBench.main(arguments:)), ("stark", StarkBench.main(arguments:)), ("hologram", HologramBench.main(arguments:))
]
for entry in suites where suite == entry.name || suite == "all" {
    let status = entry.run(arguments)
    if suite == entry.name || status != 0 { exit(status) }
}
let seeds = option("--seeds").flatMap(Int.init) ?? 3
let outDirectory = URL(fileURLWithPath: option("--out") ?? "bench-results")
let filter = option("--scenario")
let quiet = arguments.contains("--quiet")

var configuration = BenchConfiguration(seeds: seeds)
if let mode = option("--mode") { configuration.mode = mode }
// --smoothing legacy|smooth (default smooth): legacy is the Phase 0 cursor, for the before column.
if option("--smoothing") != "legacy" {
    var smoothing = CursorSmoothingConfig.standard
    // --tune key=value,key=value overrides settings for experiments: minCutoff, beta, derivativeCutoff,
    // minGain, maxGain, slowSpeed, fastSpeed, leash, horizon, lagComp, minSpeed, fullSpeed, maxLead, prediction (0/1).
    for pair in (option("--tune") ?? "").split(separator: ",") {
        let parts = pair.split(separator: "=")
        guard parts.count == 2, let value = Double(parts[1]) else { continue }
        switch parts[0] {
        case "minCutoff": smoothing.filter.minCutoff = value
        case "beta": smoothing.filter.beta = value
        case "derivativeCutoff": smoothing.filter.derivativeCutoff = value
        case "deadSpeed": smoothing.filter.deadSpeed = value
        case "minGain": smoothing.acceleration.minGain = value
        case "maxGain": smoothing.acceleration.maxGain = value
        case "slowSpeed": smoothing.acceleration.slowSpeed = value
        case "fastSpeed": smoothing.acceleration.fastSpeed = value
        case "leash": smoothing.leashTime = value
        case "horizon": smoothing.prediction.maxHorizon = value
        case "lagComp": smoothing.prediction.lagCompensation = value
        case "minSpeed": smoothing.prediction.minSpeed = value
        case "fullSpeed": smoothing.prediction.fullSpeed = value
        case "maxLead": smoothing.prediction.maxLead = value
        case "brakingFloor": smoothing.prediction.brakingFloor = value
        case "stroke": smoothing.prediction.strokeFraction = value
        case "taperStart": smoothing.prediction.taperStart = value
        case "taperEnd": smoothing.prediction.taperEnd = value
        case "prediction": smoothing.prediction.enabled = value != 0
        default: FileHandle.standardError.write(Data("unknown tuning key \(parts[0])\n".utf8))
        }
    }
    configuration.smoothing = .smooth(smoothing)
}
switch option("--profiles") {
case "ideal": configuration.profiles = [.ideal]
case "noisy": configuration.profiles = SensorProfile.standard.map { var p = $0; p.noise = .noisy; p.name += "-noisy"; return p }
default: break
}
if let filter { configuration.scenarios = ScenarioSpec.all.filter { $0.name.contains(filter) } }

// --suite hand|voice|all (default hand). voice: see VoiceBenchCommand for its options; all runs voice, then hand.
if let suite = option("--suite"), suite == "voice" || suite == "all" {
    let passed = VoiceBenchCommand.run(arguments: arguments, output: outDirectory, quiet: quiet)
    if suite == "voice" || !passed { exit(passed ? 0 : 1) }
}

if arguments.contains("--universal") {
    // --universal [--seeds N] [--users N] [--ambient-hours H] [--out DIR] [--thresholds FILE]
    var universal = UniversalConfiguration(seeds: option("--seeds").flatMap(Int.init) ?? 2,
                                           ambientHours: option("--ambient-hours").flatMap(Double.init) ?? 8)
    if let count = option("--users").flatMap(Int.init) { universal.users = Array(universal.users.prefix(count)) }
    let card = UniversalBench.run(universal) { line in if !quiet { print(line) } }
    let limits = option("--thresholds").flatMap { try? Thresholds(contentsOf: URL(fileURLWithPath: $0)) }
    do {
        try card.write(json: outDirectory.appendingPathComponent("universal.json"))
        let markdown = UniversalReport.markdown(card, thresholds: limits)
        try markdown.write(to: outDirectory.appendingPathComponent("universal.md"), atomically: true, encoding: .utf8)
        print(markdown)
    } catch {
        FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8)); exit(2)
    }
    if let limits {
        let violations = limits.violations(in: card)
        for violation in violations { FileHandle.standardError.write(Data("REGRESSION \(violation)\n".utf8)) }
        if !violations.isEmpty { exit(1) }
        print("All \(limits.metrics.count) thresholds met.")
    }
    exit(0)
}

if let id = option("--user-debug") {
    guard let user = Population.standard().first(where: { $0.id.hasPrefix(id + "-") }) else { print("no such user"); exit(2) }
    let seed = BenchRunner.seed(scenario: "onboarding", profile: user.sensor.name, index: Int(option("--index") ?? "0") ?? 0)
    let outcome = OnboardingSimulation.run(user: user, seed: seed)
    print(user.id, "done", outcome.completed, "profile", outcome.profile, "light", outcome.lighting.name)
    print(outcome.log.joined(separator: " | "))
    let tipSensor = SensorSimulator(profile: user.sensor, seed: seed, handCount: 1)
    let plan = CalibrationPlan.make(for: user.display)
    for (index, target) in plan.targets.enumerated() {
        let want = tipSensor.truthTip(of: HandTruth(present: true, blend: .point, center: user.pointing.palmCenter(forDisplay: target.position), shape: user.sensor.shape), hand: 0)
        let got = outcome.captures[index]
        print(String(format: "target %@ at (%.2f,%.2f): fingertip should be (%.3f,%.3f) captured %@", target.name, target.position.x, target.position.y, want?.x ?? -1, want?.y ?? -1, got.map { String(format: "(%.3f,%.3f)", $0.x, $0.y) } ?? "none"))
    }
    guard let calibration = outcome.calibration else { exit(0) }
    for place in [Point(0.2, 0.25), Point(0.8, 0.25), Point(0.5, 0.5), Point(0.2, 0.75), Point(0.8, 0.75)] {
        let tip = tipSensor.truthTip(of: HandTruth(present: true, blend: .point, center: user.pointing.palmCenter(forDisplay: place), shape: user.sensor.shape), hand: 0)!
        let mapped = calibration.map(tip)!
        print(String(format: "place (%.2f,%.2f): palm (%.3f,%.3f) tip (%.3f,%.3f) maps to (%.3f,%.3f)", place.x, place.y, user.pointing.palmCenter(forDisplay: place).x, user.pointing.palmCenter(forDisplay: place).y, tip.x, tip.y, mapped.x, mapped.y))
    }
    var sensor = user.sensor; sensor.lighting = outcome.lighting
    let replay = ReplaySession(layout: user.layout, routes: [Route(cameraID: "sim", displayID: 1, mapping: calibration)], selectedCameraID: "sim", pinchSensitivity: outcome.profile.pinchSensitivity)
    var random = SeededRandom(seed: UInt64(option("--random") ?? "5") ?? 5)
    let scenario = UniversalDebug.scenario(option("--scenario") ?? "hold", user, &random)
    if let specSeed = option("--spec-seed").flatMap({ UInt64($0) }), let spec = (ScenarioSpec.all + ScenarioSpec.day.map(\.spec)).first(where: { $0.name.hasSuffix(option("--scenario") ?? "") }) {
        let run = BenchRunner.run(spec, profile: sensor, seed: specSeed, smoothing: .smooth(.standard), replaySession: replay, interaction: user.interaction(pose: outcome.profile))
        print(BenchTrace.describe(run, cursorSamples: false))
        exit(0)
    }
    let run = BenchRunner.run(scenario, profile: sensor, seed: UInt64(option("--run-seed") ?? "9") ?? 9, smoothing: .smooth(.standard), replaySession: replay, interaction: user.interaction(pose: outcome.profile))
    print(UniversalDebug.summary(run), "gain", calibration.gain(around: Point(0.5, 0.5)), "fps", user.sensor.fps, "lat", user.sensor.latencyMs, "dist", user.sensor.distance, "light", outcome.lighting.name)
    print(UniversalDebug.summary(run))
    print(BenchTrace.describe(run, cursorSamples: arguments.contains("--cursor")))
    exit(0)
}

if arguments.contains("--onboarding-debug") {
    for user in Population.standard() {
        let outcome = OnboardingSimulation.run(user: user, seed: 1)
        print("\(user.id) light=\(user.sensor.lighting.name) done=\(outcome.completed) total=\(String(format: "%.1f", outcome.seconds)) active=\(String(format: "%.1f", outcome.activeSeconds)) targets=\(outcome.targets) rms=\(outcome.fitRMS.map { String(format: "%.4f", $0) } ?? "-") retries=\(outcome.retries) hints=\(outcome.hints) skipped=\(outcome.practiceSkipped)")
        if arguments.contains("--verbose") { print("   ", outcome.log.joined(separator: " | ")) }
    }
    exit(0)
}

if arguments.contains("--calibration-debug") {
    for user in Population.standard() {
        let plan = CalibrationPlan.make(for: user.display)
        let captures = plan.targets.map { user.pointing.palmCenter(forDisplay: $0.position) }
        let fit = plan.fit(captures)
        // How wrong each mapping is away from its captures: a 15 × 15 grid of the display.
        func gridError(_ c: Calibration) -> Double {
            var worst = 0.0
            for i in 0...14 { for j in 0...14 {
                let d = Point(0.1 + 0.8 * Double(i) / 14, 0.1 + 0.8 * Double(j) / 14)
                guard let m = c.map(user.pointing.palmCenter(forDisplay: d)) else { continue }
                worst = max(worst, m.distance(to: d))
            } }
            return worst
        }
        let corners = CalibrationPlan.make(for: DisplayGeometry(widthPoints: 1440, heightPoints: 900)).targets.map(\.position)
        let classic = Calibration(camera: corners.map { user.pointing.palmCenter(forDisplay: $0) }, desktop: corners)
        print(user.id, plan.targets.count, fit.map { String(format: "rms=%.4f loo=%.4f worstGrid=%.4f classicWorstGrid=%.4f", $0.rms, $0.worst.residual, gridError($0.calibration), classic.map(gridError) ?? -1) } ?? "nil")
    }
    exit(0)
}

if let trace = option("--trace") {
    // --trace scenario --profile NAME --seed N: print what the pipeline saw and did.
    let profileName = option("--profile") ?? "25fps-slow", index = option("--seed").flatMap(Int.init) ?? 0
    guard let spec = ScenarioSpec.all.first(where: { $0.name == trace }),
          let profile = (configuration.profiles + SensorProfile.standard).first(where: { $0.name == profileName }) else {
        FileHandle.standardError.write(Data("unknown scenario or profile\n".utf8)); exit(2)
    }
    print(BenchTrace.describe(BenchRunner.run(spec, profile: profile, seed: BenchRunner.seed(scenario: spec.name, profile: profile.name, index: index), smoothing: configuration.smoothing),
                          cursorSamples: arguments.contains("--cursor")))
    exit(0)
}

let card = Bench.run(configuration) { line in if !quiet { print(line) } }
let thresholds = option("--thresholds").flatMap { try? Thresholds(contentsOf: URL(fileURLWithPath: $0)) }
let baseline = option("--baseline").flatMap { try? Scorecard(contentsOf: URL(fileURLWithPath: $0)) }

do {
    try card.write(json: outDirectory.appendingPathComponent("scorecard.json"))
    let markdown = ScorecardReport.markdown(card, baseline: baseline, thresholds: thresholds)
    try markdown.write(to: outDirectory.appendingPathComponent("scorecard.md"), atomically: true, encoding: .utf8)
    print(markdown)
} catch {
    FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8))
    exit(2)
}

if let thresholds {
    let violations = thresholds.violations(in: card)
    for violation in violations { FileHandle.standardError.write(Data("REGRESSION \(violation)\n".utf8)) }
    if !violations.isEmpty { exit(1) }
    print("All \(thresholds.metrics.count) thresholds met.")
}
