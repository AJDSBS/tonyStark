import XCTest
import Gestures
@testable import Settings

final class ProfileStoreTests: XCTestCase {
    func testAFirstRunGetsTheStandardProfile() {
        XCTAssertEqual(ProfileStore(store: MemoryStore()).loadOrDefault(hasEarlierCalibration: false), .standard)
    }

    func testSomeoneWhoCalibratedBeforeKeepsTheOlderShortcuts() {
        let profile = ProfileStore(store: MemoryStore()).loadOrDefault(hasEarlierCalibration: true)
        XCTAssertEqual(profile.grammar, .extended)
        XCTAssertTrue(profile.gestureOptions.extraShortcuts)
    }

    func testASavedProfileComesBackExactlyAndWinsOverTheDefaults() {
        let store = MemoryStore()
        var profile = InteractionProfile.standard
        profile.accessibility = AccessibilityOptions(stabilization: .strong, timeScale: 2, dwellClick: DwellConfig(seconds: 1.5), oneHanded: true)
        ProfileStore(store: store).save(profile)
        XCTAssertEqual(ProfileStore(store: store).load(), profile)
        XCTAssertEqual(ProfileStore(store: store).loadOrDefault(hasEarlierCalibration: true), profile)
    }

    func testUnreadableDataIsTreatedAsNoProfile() {
        let store = MemoryStore()
        store.set(Data("not json".utf8), forKey: ProfileStore.key)
        XCTAssertNil(ProfileStore(store: store).load())
    }

    func testTheProfileAndTheCalibrationsUseDifferentKeys() {
        XCTAssertNotEqual(ProfileStore.key, CalibrationStore.key)
    }
}
