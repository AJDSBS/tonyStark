import XCTest
import AppCore
import Gestures
import Intent
import Onboarding
import Perception
import Settings
import Simulation
import Spatial
import SpatialSimulation
@testable import Voice

/// The whole app path, headless: a person sets Tony Stark up, places their screens, aims with their eyes and finger, clicks, and
/// answers a voice command's confirm question with their hand. It goes through `AppComposition` and `AppSession`, the objects the
/// Mac app builds, and every sensor is simulated. What it cannot show is how a real camera, microphone and screen behave.
final class AppPathEndToEndTests: XCTestCase {
    private struct OnboardingRun {
        var frames: [HandFrame] = []
        var permissionAt = 0.0
        var user: SyntheticUser
    }

    private func jerk(_ u: Double) -> Double {
        let x = min(1, max(0, u))
        return x * x * x * (10 - 15 * x + 6 * x * x)
    }

    /// Plays a simulated person through guided setup, closed loop: what the controller asks for decides what the hand does next.
    private func onboard(_ rig: Rig, room: inout Room) -> OnboardingRun {
        let user = Population.standard().first { $0.kind == .laptop && !$0.tremulous && !$0.needsAssistance }!
        var run = OnboardingRun(user: user)
        var random = SeededRandom(seed: 5).forked("onboarding")
        let epoch = StreamGenerator.epoch
        var sensor = SensorSimulator(profile: user.sensor, seed: 5, handCount: 1)
        var hand = HandTimeline(pose: .relaxed, center: Point(0.5, 0.95))
        var visible = false
        var lastTarget = Point(0.5, 0.5)
        var lastTransitions = -1, hintsSeen = 0, practiceAttempts = 0
        var actionAt: Double?
        var permissionGrantAt: Double?

        func palm(_ display: Point) -> Point { user.pointing.palmCenter(forDisplay: display) }
        func act(at t: Double, _ build: (inout HandTimeline) -> Void) {
            var next = HandTimeline(start: t, pose: hand.currentPose, center: hand.currentCenter)
            build(&next)
            hand = next
        }
        func travel(to p: Point) -> Double { min(2.2, 0.45 + 1.3 * lastTarget.distance(to: p)) }
        func truth(_ t: Double) -> [HandTruth] {
            [HandTruth(present: visible, blend: hand.pose.value(at: t), center: hand.center.value(at: t), shape: user.sensor.shape)]
        }

        rig.session.beginOnboarding(display: user.display, displayID: 1, now: epoch)
        XCTAssertEqual(rig.session.stage, .onboarding)
        while rig.session.stage == .onboarding {
            guard let delivered = sensor.step(truth: truth) else {
                if sensor.time > 240 { break }
                continue
            }
            let frame = delivered.frame, now = frame.time
            if now - epoch > 240 { XCTFail("onboarding did not finish in four minutes: \(String(describing: rig.session.onboarding?.step))"); break }
            let (ran, face) = room.face(at: now)
            if ran { rig.session.receive(face: face, at: now) }
            if let grant = permissionGrantAt, now >= grant, !rig.accessibilityGranted { rig.accessibilityGranted = true; run.permissionAt = now }
            run.frames.append(frame)
            rig.feed(frame)
            room.time = now
            guard rig.session.stage == .onboarding, let onboarding = rig.session.onboarding else { break }

            let tNow = now - epoch
            if onboarding.transitions != lastTransitions {
                lastTransitions = onboarding.transitions
                actionAt = now + max(0.2, user.reaction + 0.15 * random.gaussian())
            }
            if onboarding.hints.count != hintsSeen {
                hintsSeen = onboarding.hints.count
                if actionAt == nil { actionAt = now + max(0.3, user.reaction) }
            }
            guard let at = actionAt, now >= at else { continue }
            actionAt = nil
            switch onboarding.step {
            case .camera, .finished: break
            case .showHand:
                visible = true
                act(at: tNow) { $0.go(pose: .point, to: palm(Point(0.5, 0.5)), over: 0.9) }
                lastTarget = Point(0.5, 0.5)
            case .calibrate(let index):
                let target = onboarding.plan.targets[index].position
                let meant = Point(min(1, max(0, target.x + 0.012 * random.gaussian())), min(1, max(0, target.y + 0.012 * random.gaussian())))
                let over = travel(to: target)
                act(at: tNow) { $0.go(pose: .point, to: palm(meant), over: over) }
                lastTarget = target
            case .enroll(let pose):
                let blend: HandPoseBlend
                switch pose {
                case .point: blend = .point
                case .palm: blend = .palm
                case .fist: blend = .fist
                case .pinch: blend = .pinch
                }
                act(at: tNow) { $0.go(pose: blend, over: 0.3) }
            case .practice:
                practiceAttempts += 1
                XCTAssertLessThanOrEqual(practiceAttempts, 4, "the practice click never registered")
                act(at: tNow) {
                    $0.go(pose: .point, to: palm(Point(0.5, 0.5)), over: practiceAttempts == 1 ? 0.8 : 0.3)
                    $0.hold(1.3)
                    $0.pose(.palm, hold: 0.7)
                }
                lastTarget = Point(0.5, 0.5)
                actionAt = now + 3.2
            case .permissions:
                visible = false
                if permissionGrantAt == nil { permissionGrantAt = now + user.accessibilityPermissionSeconds }
            }
        }
        return run
    }

    /// "Where are your screens": the person points at each target the session shows, then shifts their head and does it again.
    private func calibrateScreens(_ rig: Rig, room: inout Room) {
        var key = "", from = room.screen.plane.point(s: 0.5, t: 1.2), target = from
        var moveStart = room.time, headStart = room.head.midpoint, moving = false
        let start = room.time
        while rig.session.stage == .screenCalibration, let calibration = rig.session.screenCalibration {
            if room.time - start > 240 { XCTFail("screen calibration did not finish: \(calibration.diagnostics)"); return }
            var pose: HandPoseBlend?
            switch calibration.phase {
            case .pointing:
                moving = false
                if let shown = calibration.target {
                    let next = "\(shown.displayID)/\(shown.position.x)/\(shown.position.y)/\(calibration.samples.count)"
                    if next != key {
                        key = next; from = room.aim ?? from
                        target = room.screen.plane.point(s: shown.position.x, t: shown.position.y)
                        moveStart = room.time
                    }
                    room.aim = Vec3.mix(from, target, jerk((room.time - moveStart) / 0.5))
                }
                pose = .point
            case .moveHead:
                if !moving { moving = true; moveStart = room.time; headStart = room.head.midpoint }
                room.head = HeadPose(midpoint: Vec3.mix(headStart, room.scene.seat.midpoint + room.scene.secondSeat, jerk((room.time - moveStart) / 1.2)))
            default:
                break
            }
            let out = room.step(pose: pose)
            if out.faceRan { rig.session.receive(face: out.face, at: out.frame.time) }
            rig.feed(out.frame)
        }
        room.head = room.scene.seat
        room.aim = nil
    }

    private func clicks(_ rig: Rig) -> [CGPoint] {
        rig.recorder.commands.compactMap { if case .click(let point, _) = $0.command { return point } else { return nil } }
    }

    func testOnboardingScreenCalibrationRayPointingGesturesAndVoiceConfirmAllFire() throws {
        let rig = Rig()
        var room = Room(seed: 21, start: StreamGenerator.epoch)

        // 1. Guided setup replaces the four-target setup; it saves the four-point mapping as the fallback and then hands over to
        // "where are your screens" because a face was seen.
        let run = onboard(rig, room: &room)
        XCTAssertEqual(rig.session.stage, .screenCalibration, "setup should lead into screen calibration; notice: \(rig.session.notice ?? "-")")
        let fallback = CalibrationStore(store: rig.store).load()
        XCTAssertEqual(fallback.map(\.displayID), [1])
        XCTAssertEqual(fallback.first?.cameraID, "sim")
        XCTAssertFalse(clicks(rig).isEmpty, "the practice click should have registered")

        // 2. Screen calibration solves and saves a model, and spatial pointing goes on the engine's aim path.
        calibrateScreens(rig, room: &room)
        XCTAssertEqual(rig.session.stage, .idle, rig.session.notice ?? "")
        XCTAssertNotNil(SpatialModelStore(store: rig.store).model(forCamera: "sim"), "the screen model was not saved")
        XCTAssertTrue(rig.session.isSpatialActive)
        XCTAssertNotNil(rig.engine.aimResolver)

        // 3. Ray pointing lands near where the person points.
        var errors: [Double] = []
        for (s, t) in [(0.2, 0.3), (0.8, 0.3), (0.5, 0.55), (0.3, 0.8), (0.75, 0.75)] {
            room.run(0.7, rig: rig, pose: .point, at: (s, t))
            room.run(1.0, rig: rig, pose: .point)
            let expected = room.desktopPoint(s, t)
            guard let cursor = rig.engine.cursor(at: room.time) else { XCTFail("no cursor while pointing at \(s), \(t)"); continue }
            errors.append(hypot(cursor.x - expected.x, cursor.y - expected.y))
        }
        XCTAssertEqual(errors.count, 5)
        XCTAssertEqual(rig.session.resolver?.mode, .ray)
        print("app-path ray pointing error (points on a 1470-wide screen): \(errors.map { Int($0) })")
        XCTAssertLessThan(errors.max() ?? .infinity, 100)
        XCTAssertLessThan(errors.reduce(0, +) / Double(max(1, errors.count)), 50)

        // 4. A palm opening after a point clicks where the ray points.
        let before = clicks(rig).count
        let center = room.desktopPoint(0.5, 0.5)
        room.run(0.7, rig: rig, pose: .point, at: (0.5, 0.5))
        room.run(1.3, rig: rig, pose: .point)
        room.run(0.9, rig: rig, pose: .palm)
        let made = clicks(rig).dropFirst(before)
        XCTAssertEqual(made.count, 1, "an open palm after a point should click once")
        if let click = made.first { XCTAssertLessThan(hypot(click.x - center.x, click.y - center.y), 160) }
        room.run(0.5, rig: rig, pose: nil)

        // 5. A risky voice command asks for confirmation; the open palm answers it and does not also click.
        let confirmation = ManualConfirmation()
        rig.session.voiceConfirmation = confirmation
        let confirmed = VoiceRig(confirmation: confirmation, start: room.time)
        confirmed.say("jarvis close the tab", after: 1)
        guard case .confirming(.spoken(.closeTab), _) = confirmed.pipeline.state else { return XCTFail("not confirming: \(confirmed.pipeline.state)") }
        XCTAssertTrue(confirmation.isWaiting)
        XCTAssertEqual(confirmed.executor.performed, [])
        room.time = confirmed.now
        let clicksBeforeConfirm = clicks(rig).count
        room.run(0.7, rig: rig, pose: .point, at: (0.5, 0.5))
        XCTAssertTrue(rig.engine.isAwaitingConfirmation, "the engine should be watching the hand for the answer")
        XCTAssertTrue(rig.presenter.events.contains { if case .confirmationAsked = $0 { return true } else { return false } })
        room.run(1.2, rig: rig, pose: .palm)
        confirmed.idle(0.3)
        XCTAssertEqual(confirmed.executor.performed, [.spoken(.closeTab)])
        XCTAssertFalse(rig.engine.isAwaitingConfirmation)
        XCTAssertEqual(clicks(rig).count, clicksBeforeConfirm, "the palm that confirmed must not click")

        // ...and a fist declines.
        let declined = VoiceRig(confirmation: confirmation, start: room.time)
        declined.say("jarvis quit spotify", after: 1)
        guard case .confirming = declined.pipeline.state else { return XCTFail("not confirming: \(declined.pipeline.state)") }
        room.time = declined.now
        room.run(0.7, rig: rig, pose: .point, at: (0.5, 0.5))
        room.run(1.0, rig: rig, pose: .fist)
        declined.idle(0.3)
        XCTAssertEqual(declined.executor.performed, [])
        XCTAssertEqual(declined.rejections.last, .declined)

        // ...and Return, which answers the same question without the hand, ends the engine's wait.
        let keyed = VoiceRig(confirmation: confirmation, start: room.time)
        keyed.say("jarvis close the tab", after: 1)
        room.time = keyed.now
        room.run(0.5, rig: rig, pose: .point, at: (0.5, 0.5))
        XCTAssertTrue(rig.engine.isAwaitingConfirmation)
        confirmation.respond(.confirmed, at: keyed.now)
        keyed.idle(0.3)
        XCTAssertEqual(keyed.executor.performed, [.spoken(.closeTab)])
        room.run(0.3, rig: rig, pose: .point)
        XCTAssertFalse(rig.engine.isAwaitingConfirmation)

        // 6. The recorded setup frames replay through a fresh app and reach the same mapping.
        let decoded = try LandmarkRecording(decoding: LandmarkRecording(frames: run.frames).encoded())
        XCTAssertEqual(decoded.frames.count, run.frames.count)
        let replayed = Rig()
        replayed.session.startsScreenCalibrationAfterOnboarding = false
        replayed.session.beginOnboarding(display: run.user.display, displayID: 1, now: StreamGenerator.epoch)
        for frame in decoded.frames {
            if run.permissionAt > 0, frame.time >= run.permissionAt { replayed.accessibilityGranted = true }
            replayed.feed(frame)
        }
        XCTAssertEqual(replayed.session.stage, .idle, "the replayed setup did not finish")
        let again = try XCTUnwrap(CalibrationStore(store: replayed.store).load().first)
        let original = try XCTUnwrap(fallback.first)
        for probe in [Point(0.3, 0.4), Point(0.5, 0.5), Point(0.7, 0.6)] {
            let a = try XCTUnwrap(original.mapping.map(probe)), b = try XCTUnwrap(again.mapping.map(probe))
            XCTAssertLessThan(a.distance(to: b), 0.03, "replay gave a different mapping at \(probe)")
        }
    }
}
