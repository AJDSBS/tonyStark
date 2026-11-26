import Foundation

/// The cohort of other voices every owner's threshold is calibrated against (AS-norm statistics
/// and the impostor tail), as speaker embeddings. Built by scripts/voice/ecapa-cohort.py from the
/// development seeds only; synthetic voices, so it should be replaced by real speakers before release.
public enum ShippedCohort {
    public static let model = ECAPACohort.model
    public static let dimension = ECAPACohort.dimension

    /// L2-normalised ECAPA embeddings, decoded once.
    public static let embeddings: [[Float]] = decode(ECAPACohort.float32Base64, dimension: ECAPACohort.dimension)

    /// The same cohort clips through CAM++ (`CAMPlusCohort`), in the same order.
    public static let campplusModel = CAMPlusCohort.model
    public static let campplusDimension = CAMPlusCohort.dimension
    public static let campplusEmbeddings: [[Float]] = decode(CAMPlusCohort.float32Base64, dimension: CAMPlusCohort.dimension)

    /// ECAPA and CAM++ fused the way `ConcatenatedSpeakerEmbedder` fuses them, for templates made
    /// with `[ECAPA, CAM++]`. Measured, not shipped: the app's speaker check is ECAPA alone.
    public static let fusedModel = model + "+" + campplusModel
    public static let fusedDimension = dimension + campplusDimension
    public static let fusedEmbeddings: [[Float]] = zip(embeddings, campplusEmbeddings).map { ConcatenatedSpeakerEmbedder.fuse([$0, $1]) }

    /// The cohort for templates made with `modelID`, or nil when none ships for that model.
    public static func embeddings(for modelID: String) -> [[Float]]? {
        switch modelID {
        case model: return embeddings
        case campplusModel: return campplusEmbeddings
        case fusedModel: return fusedEmbeddings
        default: return nil
        }
    }

    private static func decode(_ base64: String, dimension: Int) -> [[Float]] {
        guard let data = Data(base64Encoded: base64) else { return [] }
        let values: [Float] = data.withUnsafeBytes { raw in
            (0..<data.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        return stride(from: 0, to: values.count - dimension + 1, by: dimension).map { Vector.normalized(Array(values[$0..<$0 + dimension])) }
    }
}
