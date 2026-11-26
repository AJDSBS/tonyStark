import Foundation
import Gestures
import Intent
import Simulation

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
