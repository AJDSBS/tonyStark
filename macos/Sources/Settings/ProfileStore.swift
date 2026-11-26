import Foundation
import Gestures

/// The interaction profile: which grammar, the person's accessibility options, and the poses as their own hand makes
/// them. It sits beside the calibrations and has its own key, so a calibration saved before profiles existed still loads.
public struct ProfileStore {
    public static let key = "interactionProfile"
    private let store: KeyValueStore

    public init(store: KeyValueStore = UserDefaults.standard) { self.store = store }

    /// What was saved, or nil on a first run.
    public func load() -> InteractionProfile? {
        guard let data = store.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(InteractionProfile.self, from: data)
    }

    public func save(_ profile: InteractionProfile) {
        if let data = try? JSONEncoder().encode(profile) { store.set(data, forKey: Self.key) }
    }

    /// The profile to start with: the saved one; for someone who calibrated before profiles existed, the older grammar
    /// with its duplicate shortcuts, so nothing they learned stops working; for everyone else, one gesture per command.
    public func loadOrDefault(hasEarlierCalibration: Bool) -> InteractionProfile {
        if let saved = load() { return saved }
        return hasEarlierCalibration ? InteractionProfile(grammar: .extended) : .standard
    }
}
