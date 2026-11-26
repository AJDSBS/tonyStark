#if os(macOS)
import CoreML
import Foundation
import Voice

/// ECAPA-TDNN on Core ML (scripts/voice/convert-ecapa.py): 16 kHz speech in, a 192-dimensional
/// voice print out. Up to the last 10 s of an utterance is used.
public final class CoreMLSpeakerEmbedder: SpeakerEmbedder {
    public let modelID = ShippedCohort.model
    public let dimension = ShippedCohort.dimension
    private let model: MLModel

    /// `url` is a compiled .mlmodelc, or an .mlpackage that is compiled once next to it.
    public init(url: URL) throws {
        var compiled = url
        if url.pathExtension == "mlpackage" {
            compiled = url.deletingPathExtension().appendingPathExtension("mlmodelc")
            if !FileManager.default.fileExists(atPath: compiled.path) {
                let temporary = try MLModel.compileModel(at: url)
                try FileManager.default.moveItem(at: temporary, to: compiled)
            }
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: compiled, configuration: configuration)
    }

    public func embed(_ samples: [Float], sampleRate: Double) -> [Float]? {
        guard sampleRate == 16000, samples.count >= 8000 else { return nil }
        let clip = Array(samples.suffix(160_000))
        guard let input = try? MLMultiArray(shape: [1, NSNumber(value: clip.count)], dataType: .float32) else { return nil }
        let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: clip.count)
        for (i, value) in clip.enumerated() { pointer[i] = value }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: input)]),
              let output = try? model.prediction(from: features),
              let vector = output.featureValue(for: "embedding")?.multiArrayValue, vector.count == dimension else { return nil }
        return Vector.normalized((0..<vector.count).map { vector[$0].floatValue })
    }
}
#endif
