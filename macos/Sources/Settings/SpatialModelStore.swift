import Foundation
import Spatial

/// How the cursor is aimed. The spatial pointer follows the eye and the fingertip to any calibrated screen; the four-point
/// mapping is the Phase 0 fallback, kept for cameras and rooms where the face is not reliably seen.
public enum PointingPreference: String, Codable, CaseIterable {
    case spatial
    case fourPoint

    public var title: String {
        switch self {
        case .spatial: return "Follow my eyes and finger (recommended)"
        case .fourPoint: return "Four-point mapping (fallback)"
        }
    }
}

/// The calibrated screens for each camera, and the pointing choice. Each camera has one model, which holds every screen it
/// was calibrated against. The model is in the camera's own frame, so moving the chair does not invalidate it; moving the
/// camera or a screen does.
public struct SpatialModelStore {
    public static let key = "spatialModels"
    public static let preferenceKey = "pointingPreference"
    private let store: KeyValueStore

    public init(store: KeyValueStore = UserDefaults.standard) { self.store = store }

    public func load() -> [SpatialModel] {
        guard let data = store.data(forKey: Self.key) else { return [] }
        let decoded = (try? JSONDecoder().decode([Data].self, from: data)) ?? []
        return decoded.compactMap { try? SpatialModel.decode($0) }
    }

    public func model(forCamera cameraID: String) -> SpatialModel? { load().first { $0.cameraID == cameraID } }

    public func save(_ model: SpatialModel) {
        var all = load().filter { $0.cameraID != model.cameraID }
        all.append(model)
        let encoded = all.compactMap { try? $0.encoded() }
        if let data = try? JSONEncoder().encode(encoded) { store.set(data, forKey: Self.key) }
    }

    public func remove(cameraID: String) {
        let encoded = load().filter { $0.cameraID != cameraID }.compactMap { try? $0.encoded() }
        store.set(try? JSONEncoder().encode(encoded), forKey: Self.key)
    }

    public var preference: PointingPreference {
        get { store.data(forKey: Self.preferenceKey).flatMap { String(data: $0, encoding: .utf8) }.flatMap(PointingPreference.init(rawValue:)) ?? .spatial }
        nonmutating set { store.set(Data(newValue.rawValue.utf8), forKey: Self.preferenceKey) }
    }
}
