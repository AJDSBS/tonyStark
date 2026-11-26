import XCTest
@testable import Settings

final class HologramSettingsTests: XCTestCase {
    func testDefaultsShowTheHudWithSoundAndNoThumbnails() {
        let settings = HologramSettingsStore(store: MemoryStore()).load()
        XCTAssertTrue(settings.hudEnabled); XCTAssertTrue(settings.soundEnabled); XCTAssertFalse(settings.thumbnailsEnabled)
    }

    func testChoicesSurviveARestart() {
        let store = MemoryStore()
        var settings = HologramSettings()
        settings.hudEnabled = false; settings.thumbnailsEnabled = true
        HologramSettingsStore(store: store).save(settings)
        XCTAssertEqual(HologramSettingsStore(store: store).load(), settings)
    }

    func testUnreadableDataFallsBackToDefaults() {
        let store = MemoryStore()
        store.set(Data("not json".utf8), forKey: HologramSettingsStore.key)
        XCTAssertEqual(HologramSettingsStore(store: store).load(), HologramSettings())
    }
}
