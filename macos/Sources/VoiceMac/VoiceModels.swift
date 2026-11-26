#if os(macOS)
import Foundation
import Voice

/// Where the voice models live and how they get there. Whisper is downloaded from the pinned
/// manifest and every file is checked against its SHA-256; nothing unverified is loaded.
/// The ECAPA model has no hosted build yet: the owner picks the output of
/// scripts/voice/convert-ecapa.py (float32, the default) and its weights are checked against
/// `ecapaWeights` before it is copied to `ecapaPackage`.
public enum VoiceModels {
    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TonyStark/Voice", isDirectory: true)
    }

    public static var whisperFolder: URL { folder.appendingPathComponent("whisper", isDirectory: true) }
    public static var whisperModelFolder: URL { whisperFolder.appendingPathComponent(WhisperManifest.model, isDirectory: true) }
    public static var ecapaPackage: URL { folder.appendingPathComponent("ECAPA.mlpackage") }

    /// The weights convert-ecapa.py writes for the pinned SpeechBrain checkpoint (coremltools 9.0,
    /// torch 2.5.1, float32). The rest of the package carries random identifiers, so only the
    /// weights are pinned; the model is then loaded and must produce a 192-value voice print.
    static let ecapaWeights = ModelFile(path: "Data/com.apple.CoreML/weights/weight.bin", size: 83_944_768,
                                        sha256: "9f5349bb27a030f9d234db66a25c8055cea6e5cfcfe76ab37610eeab941bac6d")

    static var whisper: ModelManifest { decode(WhisperManifest.modelJSON) }
    static var tokenizer: ModelManifest { decode(WhisperManifest.tokenizerJSON) }

    private static func decode(_ json: String) -> ModelManifest {
        try! JSONDecoder().decode(ModelManifest.self, from: Data(json.utf8))
    }

    public static var whisperProblem: String? {
        let bad = whisper.invalidFiles(in: whisperFolder).count + tokenizer.invalidFiles(in: whisperModelFolder).count
        return bad > 0 ? "Whisper \(WhisperManifest.model): \(bad) files missing or failing their checksum" : nil
    }

    public static var speakerModelProblem: String? {
        let weights = ecapaPackage.appendingPathComponent(ecapaWeights.path)
        guard FileManager.default.fileExists(atPath: weights.path) else {
            return "speaker model: choose the ECAPA.mlpackage that scripts/voice/convert-ecapa.py made"
        }
        return isValid(weights) ? nil : "speaker model: ECAPA.mlpackage weights fail their checksum"
    }

    /// What is missing or fails its checksum, in words; empty when voice can start.
    public static func problems() -> [String] { [whisperProblem, speakerModelProblem].compactMap { $0 } }

    private static func isValid(_ weights: URL) -> Bool {
        guard let data = try? Data(contentsOf: weights, options: .mappedIfSafe) else { return false }
        return data.count == ecapaWeights.size && SHA256.hex(data) == ecapaWeights.sha256
    }

    /// Checks a chosen ECAPA.mlpackage against the pinned weights, copies it into place, and
    /// loads it once to prove Core ML accepts it. Runs off the main queue; completes on it.
    public static func installSpeakerModel(from source: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<Void, Error> {
                guard isValid(source.appendingPathComponent(ecapaWeights.path)) else { throw InstallError.checksum(source.lastPathComponent) }
                let compiled = ecapaPackage.deletingPathExtension().appendingPathExtension("mlmodelc")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: ecapaPackage)
                try? FileManager.default.removeItem(at: compiled)
                try FileManager.default.copyItem(at: source, to: ecapaPackage)
                let embedder = try CoreMLSpeakerEmbedder(url: ecapaPackage)
                guard embedder.embed((0..<16000).map { _ in Float.random(in: -0.1...0.1) }, sampleRate: 16000)?.count == embedder.dimension else {
                    throw InstallError.unusable(source.lastPathComponent)
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Downloads every Whisper file that is missing or wrong, verifying each one. `progress`
    /// gets a line of text and the fraction of all bytes to fetch, on the main queue.
    public static func installWhisper(progress: @escaping (String, Double) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        Task {
            do {
                let jobs = [(whisper, whisperFolder), (tokenizer, whisperModelFolder)].flatMap { manifest, destination in
                    manifest.invalidFiles(in: destination).map { (manifest, destination, $0) }
                }
                let total = Double(max(1, jobs.reduce(0) { $0 + $1.2.size }))
                var done = 0
                for (index, (manifest, destination, file)) in jobs.enumerated() {
                    guard let url = manifest.url(for: file) else { throw InstallError.badURL(file.path) }
                    let label = "Downloading \(file.path), file \(index + 1) of \(jobs.count) (\(file.size / 1_000_000) MB)"
                    let before = done
                    let temporary = try await download(url) { fraction in
                        DispatchQueue.main.async { progress(label, (Double(before) + fraction * Double(file.size)) / total) }
                    }
                    DispatchQueue.main.async { progress("Checking the SHA-256 of \(file.path)", Double(before + file.size) / total) }
                    let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
                    guard data.count == file.size, SHA256.hex(data) == file.sha256 else { throw InstallError.checksum(file.path) }
                    let target = destination.appendingPathComponent(file.path)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: target)
                    try FileManager.default.moveItem(at: temporary, to: target)
                    done += file.size
                }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                if let error { return continuation.resume(throwing: error) }
                guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    return continuation.resume(throwing: InstallError.badURL(url.lastPathComponent))
                }
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                do {
                    try FileManager.default.moveItem(at: location, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
            task.resume()
        }
    }

    public enum InstallError: Error, Equatable, CustomStringConvertible {
        case badURL(String)
        case checksum(String)
        case unusable(String)

        public var description: String {
            switch self {
            case .badURL(let name): return "could not download \(name)"
            case .checksum(let name): return "\(name) does not match its pinned SHA-256, so it was not installed"
            case .unusable(let name): return "Core ML loaded \(name) but it did not produce a voice print"
            }
        }
    }
}
#endif
