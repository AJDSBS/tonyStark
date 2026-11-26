import Foundation

/// The cohort of other voices every owner's threshold is calibrated against (AS-norm statistics
/// and the impostor tail), as ECAPA embeddings. Built by scripts/voice/ecapa-cohort.py from the
/// development seeds only; synthetic voices, so it should be replaced by real speakers before release.
public enum ShippedCohort {
    public static let model = ECAPACohort.model
    public static let dimension = ECAPACohort.dimension

    /// L2-normalised embeddings, decoded once.
    public static let embeddings: [[Float]] = {
        guard let data = Data(base64Encoded: ECAPACohort.float32Base64) else { return [] }
        let values: [Float] = data.withUnsafeBytes { raw in
            (0..<data.count / 4).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        return stride(from: 0, to: values.count - dimension + 1, by: dimension).map { Vector.normalized(Array(values[$0..<$0 + dimension])) }
    }()
}
