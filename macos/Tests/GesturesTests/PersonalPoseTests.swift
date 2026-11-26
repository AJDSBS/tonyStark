import XCTest
@testable import Gestures
import Perception

final class PersonalPoseTests: XCTestCase {
    private func features(_ reach: [Double], pinch: Double = 1.2, lifted: Bool = true) -> PoseFeatures {
        PoseFeatures(reach: reach, straight: reach.map { $0 > 1.3 }, thumbIndex: pinch, thumbMiddle: pinch, tipsLifted: lifted)
    }

    private func enrolled(extended: Double, folded: Double, spread: Double = 0.03, count: Int = 20) -> PoseEnrollment {
        var e = PoseEnrollment()
        for i in 0..<count {
            let wobble = spread * sin(Double(i) * 1.7)
            e.add(features([extended + wobble, extended + wobble, extended + wobble, extended + wobble]), as: .palm)
            e.add(features([folded + wobble, folded + wobble, folded + wobble, folded + wobble], lifted: false), as: .fist)
            e.add(features([extended + wobble, folded + wobble, folded + wobble, folded + wobble]), as: .point)
            e.add(features([extended, extended, folded, folded], pinch: 0.3), as: .pinch)
        }
        return e
    }

    func testATypicalHandFitsNearTheShippedThresholds() {
        let profile = enrolled(extended: 1.85, folded: 0.8).fit()
        XCTAssertTrue(profile.unresolvedFingers.isEmpty)
        for i in 0..<4 {
            XCTAssertTrue(profile.thresholds.extendedAbove[i] > profile.thresholds.foldedBelow[i])
            XCTAssertTrue((1.2...1.65).contains(profile.thresholds.extendedAbove[i]))
        }
    }

    func testAStiffHandGetsItsOwnBoundaryInsteadOfTheShippedOne() {
        let profile = enrolled(extended: 1.5, folded: 1.2).fit()
        XCTAssertTrue(profile.unresolvedFingers.isEmpty, "\(profile.unresolvedFingers)")
        for i in 0..<4 {
            XCTAssertTrue((1.2...1.5).contains(profile.thresholds.extendedAbove[i]), "\(profile.thresholds.extendedAbove[i])")
            XCTAssertLessThan(profile.thresholds.foldedBelow[i], 1.5)
        }
        XCTAssertTrue(profile.thresholds.isValid)
    }

    func testReadingsTooCloseTogetherKeepTheShippedThresholds() {
        let profile = enrolled(extended: 1.3, folded: 1.25).fit()
        XCTAssertEqual(profile.unresolvedFingers.count, 4)
        XCTAssertEqual(profile.thresholds, PoseThresholds.standard)
    }

    func testTooFewSamplesChangeNothing() {
        XCTAssertEqual(enrolled(extended: 1.8, folded: 0.8, count: 3).fit().thresholds, PoseThresholds.standard)
    }

    func testFittedThresholdsAreAlwaysOrderedAndInRange() {
        for (hi, lo) in [(2.2, 0.6), (1.7, 1.0), (1.45, 1.15)] {
            let t = enrolled(extended: hi, folded: lo).fit().thresholds
            for i in 0..<4 {
                XCTAssertLessThanOrEqual(t.bentAbove[i], t.foldedBelow[i])
                XCTAssertLessThan(t.foldedBelow[i], t.extendedAbove[i])
            }
        }
    }

    func testPinchSensitivityFollowsHowCloseThePinchGets() {
        let tight = enrolled(extended: 1.85, folded: 0.8).fit()
        XCTAssertTrue((0.25...0.65).contains(tight.pinchSensitivity))
    }

    func testTheAdapterFollowsSlowChangeButNeverFarFromTheEnrolledBoundary() {
        let base = PoseThresholds.standard
        var adapter = PoseAdapter(base: base)
        for _ in 0..<5000 {
            adapter.observe(features([1.6, 1.6, 1.6, 1.6]), pose: .palm)
            adapter.observe(features([0.5, 0.5, 0.5, 0.5], lifted: false), pose: .fist)
        }
        for i in 0..<4 { XCTAssertLessThanOrEqual(abs(adapter.thresholds.extendedAbove[i] - base.extendedAbove[i]), adapter.reach + 1e-9) }
        XCTAssertNotEqual(adapter.thresholds, base)
    }

    func testTheAdapterIgnoresPosesItCannotLearnFrom() {
        var adapter = PoseAdapter(base: .standard)
        adapter.observe(features([1.6, 0.9, 0.9, 0.9]), pose: .other)
        XCTAssertEqual(adapter.thresholds, .standard)
    }

    func testProfilesSurviveEncoding() throws {
        let profile = enrolled(extended: 1.85, folded: 0.8).fit()
        let decoded = try JSONDecoder().decode(PersonalPoseProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded, profile)
    }
}
