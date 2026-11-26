import Foundation

/// Where settings are kept. UserDefaults is the app's store; tests use memory.
/// Per-user profiles will sit on top of this seam.
public protocol KeyValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

extension UserDefaults: KeyValueStore {
    public func set(_ data: Data?, forKey key: String) { set(data as Any?, forKey: key) }
}

public final class MemoryStore: KeyValueStore {
    private var values: [String: Data] = [:]
    public init() {}
    public func data(forKey key: String) -> Data? { values[key] }
    public func set(_ data: Data?, forKey key: String) { values[key] = data }
}

/// Saved camera/display calibrations. Uses the same key and JSON layout the app
/// has always used, so existing calibrations keep working.
public struct CalibrationStore {
    public static let key = "displayCalibrations"
    private let store: KeyValueStore

    public init(store: KeyValueStore = UserDefaults.standard) { self.store = store }

    public func load() -> [SavedCalibration] {
        guard let data = store.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([SavedCalibration].self, from: data)) ?? []
    }

    public func save(_ calibrations: [SavedCalibration]) {
        if let data = try? JSONEncoder().encode(calibrations) { store.set(data, forKey: Self.key) }
    }
}
