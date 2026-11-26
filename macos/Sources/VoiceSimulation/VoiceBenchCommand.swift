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
public enum VoiceBenchCommand {
    /// Runs the suite; returns false when a threshold is violated.
    public static func run(arguments: [String], output: URL, quiet: Bool) -> Bool {
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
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
