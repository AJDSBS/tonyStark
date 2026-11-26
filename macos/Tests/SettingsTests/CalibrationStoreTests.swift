import XCTest
import Gestures
import Intent
import Perception
import Settings

final class CalibrationStoreTests: XCTestCase {
    private func saved(camera: String, display: DisplayID) -> SavedCalibration {
        let corners = [Point(0.1, 0.1), Point(0.9, 0.1), Point(0.9, 0.9), Point(0.1, 0.9)]
        let desktop = [Point(0.12, 0.12), Point(0.88, 0.12), Point(0.88, 0.88), Point(0.12, 0.88)]
        return SavedCalibration(cameraID: camera, displayID: display, desktopSignature: "1:0,0,1440,900",
                                mapping: Calibration(camera: corners, desktop: desktop)!)
    }

    func testCalibrationsRoundTripThroughAStore() {
        let store = CalibrationStore(store: MemoryStore())
        XCTAssertEqual(store.load(), [])
        let calibrations = [saved(camera: "built-in", display: 1), saved(camera: "usb", display: 2)]
        store.save(calibrations)
        XCTAssertEqual(store.load(), calibrations)
        XCTAssertEqual(store.load().first?.id, "built-in|1")
    }

    func testCorruptDataLoadsAsEmpty() {
        let memory = MemoryStore()
        memory.set(Data("not json".utf8), forKey: CalibrationStore.key)
        XCTAssertEqual(CalibrationStore(store: memory).load(), [])
    }

    func testStoredLayoutMatchesWhatEarlierVersionsWrote() throws {
        let memory = MemoryStore()
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved(camera: "c", display: 7)])) as? [[String: Any]]
        XCTAssertEqual(Set(json?.first?.keys.map { $0 } ?? []), ["cameraID", "displayID", "desktopSignature", "mapping"])
        XCTAssertEqual(CalibrationStore.key, "displayCalibrations")
        _ = memory
    }
}
