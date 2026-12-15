import XCTest
import AppCore
import Gestures
import Intent
import Perception
@testable import Voice

/// End-to-end fusion in the app path: camera frames move the hand-driven cursor while voice audio decides what "this" means.
final class VoiceGestureFusionTests: XCTestCase {
    func testSpokenThisResolvesToTheHandDrivenCursorAheadOfTheMouseFallback() {
        let room = ChpRoom()
        // The scripted microphone fallback is always (400, 300). The hand is held at the center of the screen;
        // if voice averages in or prefers the mouse, this target is nowhere near the hand's cursor.
        room.hold(.point, 2.2)
        room.say("jarvis close this", after: 1)
        guard case .confirming(.spoken(.closeWindow(let target)), _) = room.voice.pipeline.state, let point = target else {
            return XCTFail("not waiting to confirm a pointed close: \(room.voice.pipeline.state)")
        }
        XCTAssertEqual(point.x, 735, accuracy: 35)
        XCTAssertEqual(point.y, 459.5, accuracy: 35)
        XCTAssertGreaterThan(hypot(point.x - 400, point.y - 300), 200, "the mouse fallback won over the hand-driven cursor")
    }
}
