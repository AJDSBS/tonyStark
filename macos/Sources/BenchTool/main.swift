import Foundation
import Simulation

// Usage: tonystark-bench [--seeds N] [--mode NAME] [--out DIR] [--thresholds FILE] [--baseline FILE]
//                        [--profiles ideal|noisy] [--scenario SUBSTRING] [--quiet]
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
    print(BenchTrace.describe(BenchRunner.run(spec, profile: profile, seed: BenchRunner.seed(scenario: spec.name, profile: profile.name, index: index), makeRenderer: configuration.makeRenderer)))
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
