import XCTest
import Gestures
import Intent
import Perception

final class CursorTrackTests: XCTestCase {
    private let prediction = PredictionConfig(maxHorizon: 0.1, lagCompensation: 1, minSpeed: 150, fullSpeed: 600, maxLead: 100)

    func testAnEmptyTrackDrawsNothing() {
        let track = CursorTrack(prediction: prediction)
        XCTAssertNil(track.position(at: 5)); XCTAssertFalse(track.isActive)
        track.update(position: CGPoint(x: 10, y: 10), velocity: .zero, lag: 0, at: 1)
        XCTAssertTrue(track.isActive)
        track.clear()
        XCTAssertNil(track.position(at: 5))
    }

    func testASampleOlderThanTheMaximumAgeDrawsNothing() {
        let track = CursorTrack(prediction: prediction)
        track.update(position: CGPoint(x: 5, y: 5), velocity: .zero, lag: 0, at: 1)
        XCTAssertNotNil(track.position(at: 1.29, maxAge: 0.3))
        XCTAssertNil(track.position(at: 1.31, maxAge: 0.3))
        XCTAssertNotNil(track.position(at: 9), "no limit by default")
    }

    func testTheSampleIsCarriedForwardAlongItsVelocityForTheTimeSinceCapture() {
        let track = CursorTrack(prediction: prediction)
        track.update(position: CGPoint(x: 100, y: 50), velocity: CGPoint(x: 600, y: -300), lag: 0.01, at: 2)
        let at0 = track.position(at: 2)!, at30 = track.position(at: 2.03)!
        XCTAssertEqual(at0.x, 100 + 600 * 0.01, accuracy: 1e-9)
        XCTAssertEqual(at30.x, 100 + 600 * 0.04, accuracy: 1e-9)
        XCTAssertEqual(at30.y, 50 - 300 * 0.04, accuracy: 1e-9)
    }

    func testLookAheadIsCappedInTimeAndDistance() {
        let track = CursorTrack(prediction: prediction)
        track.update(position: .zero, velocity: CGPoint(x: 500, y: 0), lag: 0, at: 0)
        XCTAssertEqual(track.position(at: 5)!.x, 500 * 0.1, accuracy: 1e-9, "a frame that never arrives cannot extend the look-ahead past the horizon")
        track.update(position: .zero, velocity: CGPoint(x: 5000, y: 0), lag: 0, at: 0)
        XCTAssertEqual(track.position(at: 0.05)!.x, 100, accuracy: 1e-9, "distance cap")
        track.update(position: .zero, velocity: CGPoint(x: 5000, y: 0), leadLimit: 12, lag: 0, at: 0)
        XCTAssertEqual(track.position(at: 0.05)!.x, 12, accuracy: 1e-9, "the per-sample limit wins when smaller")
    }

    func testABrakingHandIsNotLookedAheadPastWhereItWouldStop() {
        let track = CursorTrack(prediction: prediction)
        track.update(position: .zero, velocity: CGPoint(x: 400, y: 0), deceleration: 8000, lag: 0, at: 0)
        // It stops after 0.05 s having covered 400² / (2 · 8000) = 10 points.
        XCTAssertEqual(track.position(at: 0.09)!.x, 10, accuracy: 1e-9)
        XCTAssertEqual(track.position(at: 0.025)!.x, 400 * 0.025 - 8000 * 0.025 * 0.025 / 2, accuracy: 1e-9)
    }

    func testDisabledPredictionReturnsTheSamplePosition() {
        let track = CursorTrack(prediction: .off)
        track.update(position: CGPoint(x: 7, y: 8), velocity: CGPoint(x: 900, y: 0), lag: 0.05, at: 0)
        XCTAssertEqual(track.position(at: 1), CGPoint(x: 7, y: 8))
        track.configure(prediction); track.update(position: CGPoint(x: 7, y: 8), velocity: CGPoint(x: 900, y: 0), lag: 0, at: 0)
        XCTAssertGreaterThan(track.position(at: 0.05)!.x, 7)
    }

    func testReadingWhileAnotherThreadWritesIsSafe() {
        let track = CursorTrack(prediction: prediction)
        let done = expectation(description: "reader finished")
        let reader = Thread {
            for i in 0..<20000 { _ = track.position(at: Double(i) / 1000) }
            done.fulfill()
        }
        reader.start()
        for i in 0..<20000 {
            track.update(position: CGPoint(x: Double(i), y: 0), velocity: CGPoint(x: 300, y: 0), lag: 0.01, at: Double(i) / 1000)
            if i % 5000 == 0 { track.clear() }
        }
        wait(for: [done], timeout: 10)
    }
}
