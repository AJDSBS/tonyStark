import Foundation

/// What the user has chosen for the holographic HUD. Thumbnails default to off because they need the Screen Recording permission.
public struct HologramSettings: Codable, Equatable {
    public var hudEnabled = true
    public var soundEnabled = true
    public var thumbnailsEnabled = false

    public init() {}
}

public struct HologramSettingsStore {
    public static let key = "hologramSettings"
    private let store: KeyValueStore

    public init(store: KeyValueStore = UserDefaults.standard) { self.store = store }

    public func load() -> HologramSettings {
        guard let data = store.data(forKey: Self.key) else { return HologramSettings() }
        return (try? JSONDecoder().decode(HologramSettings.self, from: data)) ?? HologramSettings()
    }

    public func save(_ settings: HologramSettings) {
        if let data = try? JSONEncoder().encode(settings) { store.set(data, forKey: Self.key) }
    }
}
