import Foundation
import Voice

/// `tonystark-bench --suite voice`: options and output files for the voice scorecard.
///
///     --corpus DIR          corpus from scripts/voice/generate-corpus.py (acoustic suites need it)
///     --embeddings FILE     embeddings from scripts/voice/eval-ecapa.py instead of the reference embedder
///     --transcripts FILE    real recognizer output from scripts/voice/eval-asr.py instead of the ASR error model
///     --thresholds FILE     gate (Benchmarks/thresholds-voice.json)
///     --name NAME           output file stem (default voice), written as NAME.json and NAME.md in --out
///     --asr-final-ms N      modelled delay of the final transcript after speech ends (default 180)
///     --cohort seed         calibrate against each seed's cohort clips instead of the shipped cohort
///     --fit-replay DIRS     fit ReplayDetector weights on the dev clips of these comma-separated corpora and print them as Swift
///     --z Z                 calibrate thresholds at cohort mean + Z sd instead of CalibrationPolicy.standard (for development seeds)
///     --no-adaptation, --no-replay-detector, --no-retry-averaging   turn one Phase 7 defence off, to measure what it does
public enum VoiceBenchCommand {
    /// Runs the suite; returns false when a threshold is violated.
    public static func run(arguments: [String], output: URL, quiet: Bool) -> Bool {
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        if let dirs = option("--fit-replay") {
            let corpora = dirs.split(separator: ",").compactMap { try? VoiceCorpus(directory: URL(fileURLWithPath: String($0))) }
            let samples = corpora.flatMap { ReplayDetectorTraining.samples($0) }
            let seeds = corpora.flatMap(\.manifest.seeds).map(String.init).joined(separator: ", ")
            let detector = ReplayDetectorTraining.fit(samples, source: "logistic regression on development seeds \(seeds): \(samples.filter { !$0.replay }.count) live, \(samples.filter(\.replay).count) replayed clips")
            print(ReplayDetectorTraining.swiftSource(detector))
            let live = samples.filter { !$0.replay }.map { detector.probability($0.features) }
            let replayed = samples.filter(\.replay).map { detector.probability($0.features) }
            for q in [0.99, 0.995, 0.999] {
                let t = Vector.quantile(live, q)
                print(String(format: "live q%.3f = %.3f: replays at or above it %.3f", q, t, Double(replayed.filter { $0 >= t }.count) / Double(max(1, replayed.count))))
            }
            return !samples.isEmpty
        }
        var configuration = VoiceBenchConfiguration()
        do {
            if let path = option("--corpus") { configuration.corpus = try VoiceCorpus(directory: URL(fileURLWithPath: path)) }
            if let path = option("--embeddings") { configuration.embeddings = try ExternalEmbeddings(contentsOf: URL(fileURLWithPath: path)) }
            if let path = option("--transcripts") { configuration.transcripts = try RecordedTranscripts(contentsOf: URL(fileURLWithPath: path)) }
        } catch {
            FileHandle.standardError.write(Data("could not read voice inputs: \(error)\n".utf8))
            return false
        }
        if option("--cohort") == "seed" { configuration.shippedCohort = false }
        if let z = option("--z").flatMap(Double.init) { configuration.calibration.rule = .gaussianTail(z: z) }
        if arguments.contains("--no-adaptation") { configuration.adaptation = nil }
        if arguments.contains("--no-replay-detector") { configuration.replayDetector = nil }
        if arguments.contains("--no-retry-averaging") { configuration.averageRetries = false }
        if let ms = option("--asr-final-ms").flatMap(Double.init) { configuration.finalDelay = ms / 1000 }
        if let ms = option("--asr-partial-ms").flatMap(Double.init) { configuration.partialDelay = ms / 1000 }
        let card = VoiceBench.run(configuration) { line in if !quiet { print(line) } }
        let thresholds = option("--thresholds").flatMap { try? VoiceThresholds(contentsOf: URL(fileURLWithPath: $0)) }
        let name = option("--name") ?? "voice"
        let markdown = VoiceReport.markdown(card, thresholds: thresholds, title: "Voice scorecard (\(name))")
        do {
            try card.write(json: output.appendingPathComponent("\(name).json"))
            try markdown.write(to: output.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
        } catch {
            FileHandle.standardError.write(Data("could not write results: \(error)\n".utf8))
            return false
        }
        print(markdown)
        guard let thresholds else { return true }
        let violations = thresholds.violations(in: card)
        for violation in violations { FileHandle.standardError.write(Data("REGRESSION \(violation)\n".utf8)) }
        if violations.isEmpty { print("All \(thresholds.metrics.count) voice thresholds met.") }
        return violations.isEmpty
    }
}
