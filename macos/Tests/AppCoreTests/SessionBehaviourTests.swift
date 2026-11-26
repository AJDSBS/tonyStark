import XCTest
import AppCore
import Perception
import Simulation

final class SessionBehaviourTests: XCTestCase {
    func testOnboardingRedrawsOnlyWhenWhatTheCardSaysChanges() {
        let rig = Rig()
        var changes = 0
        rig.session.onChange = { changes += 1 }
        rig.session.beginOnboarding(display: DisplayKind.laptop.geometry, displayID: 1, now: 1)
        let afterBegin = changes
        for i in 0..<150 { rig.feed(HandFrame(source: "sim", time: 1 + Double(i) / 30, aspectRatio: 4.0 / 3, hands: [])) }
        XCTAssertLessThanOrEqual(changes - afterBegin, 3, "five seconds of empty frames should redraw the card once or twice, not 150 times")
        XCTAssertEqual(rig.session.onboarding?.step, .showHand)
    }

    func testEscapeStyleCancelLeavesNothingBehind() {
        let rig = Rig()
        rig.session.beginOnboarding(display: DisplayKind.laptop.geometry, displayID: 1, now: 1)
        rig.session.cancelSetup()
        XCTAssertEqual(rig.session.stage, .idle)
        XCTAssertNil(rig.session.onboarding)
        XCTAssertTrue(rig.session.provisionalRoutes.isEmpty)
    }
}
