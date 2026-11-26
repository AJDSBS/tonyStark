#if os(macOS)
import Foundation
import Voice

/// Where the voice models live and how they get there. Whisper is downloaded from the pinned
/// manifest and every file is checked against its SHA-256; nothing unverified is loaded.
/// The ECAPA model has no hosted build yet: put the output of scripts/voice/convert-ecapa.py
/// at `ecapaPackage`.
public enum VoiceModels {
    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TonyStark/Voice", isDirectory: true)
    }

    public static var whisperFolder: URL { folder.appendingPathComponent("whisper", isDirectory: true) }
    public static var whisperModelFolder: URL { whisperFolder.appendingPathComponent(WhisperManifest.model, isDirectory: true) }
    public static var ecapaPackage: URL { folder.appendingPathComponent("ECAPA.mlpackage") }

    static var whisper: ModelManifest { decode(WhisperManifest.modelJSON) }
    static var tokenizer: ModelManifest { decode(WhisperManifest.tokenizerJSON) }

    private static func decode(_ json: String) -> ModelManifest {
        try! JSONDecoder().decode(ModelManifest.self, from: Data(json.utf8))
    }

    /// What is missing or fails its checksum, in words; empty when voice can start.
    public static func problems() -> [String] {
        var out: [String] = []
        let bad = whisper.invalidFiles(in: whisperFolder).count + tokenizer.invalidFiles(in: whisperModelFolder).count
        if bad > 0 { out.append("Whisper \(WhisperManifest.model): \(bad) files missing or failing their checksum") }
        let compiled = ecapaPackage.deletingPathExtension().appendingPathExtension("mlmodelc")
        if !FileManager.default.fileExists(atPath: ecapaPackage.path), !FileManager.default.fileExists(atPath: compiled.path) {
            out.append("speaker model: run scripts/voice/convert-ecapa.py and place ECAPA.mlpackage in \(folder.path)")
        }
        return out
    }

    /// Downloads every Whisper file that is missing or wrong, verifying each one.
    public static func installWhisper(progress: @escaping (String) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        Task {
            do {
                for (manifest, destination) in [(whisper, whisperFolder), (tokenizer, whisperModelFolder)] {
                    for file in manifest.invalidFiles(in: destination) {
                        guard let url = manifest.url(for: file) else { throw InstallError.badURL(file.path) }
                        DispatchQueue.main.async { progress("Downloading \(file.path) (\(file.size / 1_000_000) MB)") }
                        let (temporary, _) = try await URLSession.shared.download(from: url)
                        let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
                        guard data.count == file.size, SHA256.hex(data) == file.sha256 else { throw InstallError.checksum(file.path) }
                        let target = destination.appendingPathComponent(file.path)
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? FileManager.default.removeItem(at: target)
                        try FileManager.default.moveItem(at: temporary, to: target)
                    }
                }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    public enum InstallError: Error, Equatable {
        case badURL(String)
        case checksum(String)
    }
}
#endif
