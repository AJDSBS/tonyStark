import Foundation
import Gestures
import Intent
import Onboarding
import Perception
import Settings
import Spatial
import Voice

/// What setup produced, handed to the host when it finishes.
public struct OnboardingResult: Equatable {
    public var cameraID: String
    public var displayID: DisplayID
    public var calibration: Calibration
    public var profile: InteractionProfile
}

/// The composition root of the running app, with no window, camera or microphone of its own, so the app and a headless test
/// run the same wiring. The host feeds it what the sensors see (`receive(_:)` for hand frames, `receive(face:at:)` for the face
/// tracker) and draws what it exposes (the onboarding prompt, the screen calibration view model, the recalibration hint).
///
/// It joins the pieces that were built apart:
/// - Phase 2's `OnboardingController`, which replaces the four-target setup as the first thing a new user sees, and saves the
///   four-point mapping it fits as the fallback.
/// - Phase 4's `ScreenCalibrationSession` ("where are your screens"), which runs after it and saves a `SpatialModel`.
/// - The `SpatialAimResolver` (ray pointing, the air trackpad, the `RecalibrationMonitor`) on the engine's aim path, so its
///   output goes through the Phase 1 cursor smoothing, hold and display-rate rendering like any other aim.
/// - The face tracker's presence signal, which voice reads as a second factor.
/// - The confirm step of a risky voice command, answered by the engine from an open palm or a fist, with Return and Esc kept.
public final class AppSession {
    public enum Stage: Equatable {
        case idle
        case onboarding
        case screenCalibration
    }

    public let engine: IntentEngine
    public let presence = FacePresenceFilter()
    /// The mouth openings the face tracker reports, which voice compares with what it hears to tell a person from a recording.
    public let mouth = MouthActivityRecorder()
    /// The face tracker runs at about 12 Hz and skips frames when the CPU is busy, so a face this old still counts while screens are placed.
    static let calibrationFaceMaximumAge = 0.15
    public private(set) var stage = Stage.idle
    public private(set) var onboarding: OnboardingController?
    public private(set) var screenCalibration: ScreenCalibrationSession?
    public private(set) var resolver: SpatialAimResolver?
    public private(set) var recalibrationHint: String?
    public private(set) var latestFace: FaceEstimate?
    /// The mapping onboarding has fitted, offered as a route while the user practices a click with it.
    public private(set) var provisionalRoutes: [Route] = []
    /// A line about how the last step went, for the host to show: a skipped screen calibration, a failed solve.
    public private(set) var notice: String?

    /// The camera that serves the pointer. Set when the user picks or starts a camera.
    public var cameraID: String?
    public var intrinsics = CameraIntrinsics.assumed(width: 640, height: 480)
    public var displays: DisplaySizeProviding
    /// The display the selected camera is built into, if any, which pins that screen's position next to the lens.
    public var cameraMountDisplayID: DisplayID?
    public var desktopSignature: () -> String
    public var accessibilityGranted: () -> Bool = { true }
    public var cameraRunning: () -> Bool = { true }
    /// Runs the "where are your screens" step on its own after onboarding, when a face has been seen.
    public var startsScreenCalibrationAfterOnboarding = true
    public var onChange: (() -> Void)?
    public var onOnboardingFinished: ((OnboardingResult) -> Void)?
    public var onRecalibrationNeeded: ((String) -> Void)?
    /// The risky-command confirm step of voice. The engine answers it from the hand; the keys stay with the controller.
    public weak var voiceConfirmation: ManualConfirmation?

    private let calibrations: CalibrationStore
    private let profiles: ProfileStore
    private let spatial: SpatialModelStore
    private var onboardingDisplay: DisplayID?
    private var pointingPreference: PointingPreference

    public init(engine: IntentEngine, displays: DisplaySizeProviding, store: KeyValueStore, desktopSignature: @escaping () -> String) {
        self.engine = engine; self.displays = displays; self.desktopSignature = desktopSignature
        calibrations = CalibrationStore(store: store); profiles = ProfileStore(store: store); spatial = SpatialModelStore(store: store)
        pointingPreference = spatial.preference
        engine.onClick = { [weak self] _ in self?.practiceClicked() }
    }

    public var isSpatialActive: Bool { engine.aimResolver != nil }
    public var preference: PointingPreference { pointingPreference }

    /// Face tracking has produced a confident face within the last two seconds.
    public func faceSeen(at time: Double) -> Bool {
        guard let face = latestFace else { return false }
        return time - face.time <= 2 && face.confidence >= 0.5
    }

    // MARK: Sensors

    /// One hand-tracker frame from `cameraID`.
    public func receive(_ frame: HandFrame, observed: (HandObservation) -> Void = { _ in }) {
        pollConfirmation(at: frame.time)
        switch stage {
        case .idle:
            engine.process(frame, observed: observed)
        case .onboarding:
            driveOnboarding(frame)
        case .screenCalibration:
            driveScreenCalibration(frame)
        }
    }

    /// One face-tracker result, or nil when the frame had no face. It feeds the presence signal voice reads and the pointer's eye.
    public func receive(face: FaceEstimate?, at time: Double) {
        presence.record(face, at: time)
        if let opening = face?.mouthOpening { mouth.record(opening: opening, at: time) }
        latestFace = face ?? (latestFace.flatMap { time - $0.time > 1 ? nil : $0 })
        resolver?.observe(face: face)
    }

    /// Call on a timer while the cameras run (about ten times a second): the confirm bridge, the permission step.
    public func tick(now: Double) {
        pollConfirmation(at: now)
        guard stage == .onboarding, onboarding?.step == .permissions, accessibilityGranted() else { return }
        onboarding?.permissionsGranted(at: now)
        advanceOnboarding(at: now)
    }

    // MARK: Onboarding

    /// Starts guided setup for the display the user is at. The camera must already be running.
    public func beginOnboarding(display: DisplayGeometry, displayID: DisplayID, now: Double) {
        let controller = OnboardingController(display: display, now: now)
        onboarding = controller; onboardingDisplay = displayID
        screenCalibration = nil; notice = nil; provisionalRoutes = []; lastShown = nil
        stage = .onboarding
        engine.resetInteraction(); engine.resetRouting()
        if cameraRunning() { controller.cameraReady(at: now) }
        if accessibilityGranted() { controller.permissionsGranted(at: now) }
        onChange?()
    }

    public func skipPractice(now: Double) {
        onboarding?.skipPractice(at: now)
        advanceOnboarding(at: now)
    }

    /// Leaves guided setup without saving anything.
    public func cancelSetup() {
        screenCalibration?.cancel()
        onboarding = nil; screenCalibration = nil; provisionalRoutes = []
        stage = .idle
        engine.resetInteraction(); engine.resetRouting()
        onChange?()
    }

    private func practiceClicked() {
        guard stage == .onboarding, onboarding?.step == .practice else { return }
        clickDuringPractice = true
    }

    private var clickDuringPractice = false
    private var lastShown: OnboardingShown?

    private struct OnboardingShown: Equatable {
        var prompt: OnboardingPrompt
        var hints: Int
    }

    private func driveOnboarding(_ frame: HandFrame) {
        guard let onboarding else { return }
        if onboarding.step == .camera { onboarding.cameraReady(at: frame.time); onChange?() }
        var features: PoseFeatures?, aim: Point?
        if frame.hands.count == 1 {
            let geometry = SpatialHandGeometry(image: frame.hands[0].image, world: frame.hands[0].world)
            features = geometry.features(); aim = frame.hands[0].image["indexTip"]
        }
        onboarding.update(OnboardingInput(time: frame.time, features: features, aim: aim, light: frame.light))
        advanceOnboarding(at: frame.time)
        guard onboarding.step == .practice, !provisionalRoutes.isEmpty else { return }
        clickDuringPractice = false
        engine.process(frame)
        guard clickDuringPractice else { return }
        clickDuringPractice = false
        onboarding.practiceClicked(at: frame.time)
        advanceOnboarding(at: frame.time)
    }

    private func advanceOnboarding(at now: Double) {
        guard let onboarding, stage == .onboarding else { return }
        if onboarding.step == .practice, provisionalRoutes.isEmpty, let mapping = onboarding.calibration, let cameraID, let displayID = onboardingDisplay {
            provisionalRoutes = [Route(cameraID: cameraID, displayID: displayID, mapping: mapping)]
            var practice = profiles.loadOrDefault(hasEarlierCalibration: false)
            practice.pose = onboarding.profile
            engine.profile = practice
        }
        if onboarding.isFinished { return finishOnboarding(at: now) }
        let shown = OnboardingShown(prompt: onboarding.prompt, hints: onboarding.hints.count)
        guard shown != lastShown else { return }
        lastShown = shown
        onChange?()
    }

    private func finishOnboarding(at now: Double) {
        guard let onboarding, let mapping = onboarding.calibration, let cameraID, let displayID = onboardingDisplay else { return }
        var saved = calibrations.load().filter { !($0.cameraID == cameraID && $0.displayID == displayID) }
        saved.append(SavedCalibration(cameraID: cameraID, displayID: displayID, desktopSignature: desktopSignature(), mapping: mapping))
        calibrations.save(saved)
        var profile = profiles.loadOrDefault(hasEarlierCalibration: false)
        profile.pose = onboarding.profile
        profiles.save(profile)
        engine.profile = profile
        provisionalRoutes = []
        self.onboarding = nil
        stage = .idle
        engine.resetInteraction(); engine.resetRouting()
        onOnboardingFinished?(OnboardingResult(cameraID: cameraID, displayID: displayID, calibration: mapping, profile: profile))
        if startsScreenCalibrationAfterOnboarding, pointingPreference == .spatial {
            if faceSeen(at: now) { _ = beginScreenCalibration(now: now) }
            else { notice = "Your face was not seen, so aiming uses the four-point mapping. Choose Where are your screens… once your face is in view." }
        }
        onChange?()
    }

    // MARK: Screen calibration

    /// The displays as calibration needs them: where each is on the desktop and how big it is, with the camera's mount if it is built in.
    public func calibrationScreens() -> [CalibrationScreen] {
        displays.displayIDs.compactMap { id in
            guard let bounds = displays.bounds(of: id), let size = displays.physicalSize(of: id) else { return nil }
            return CalibrationScreen(displayID: id, bounds: bounds, size: size, cameraMount: id == cameraMountDisplayID ? .builtIn : nil)
        }
    }

    /// Starts "where are your screens". False when there is no camera or no display to calibrate.
    @discardableResult
    public func beginScreenCalibration(now: Double) -> Bool {
        let screens = calibrationScreens()
        guard let cameraID, !screens.isEmpty else { return false }
        let session = ScreenCalibrationSession(screens: screens, cameraID: cameraID, intrinsics: intrinsics)
        session.onChange = { [weak self] in self?.screenCalibrationChanged() }
        screenCalibration = session; notice = nil; recalibrationHint = nil
        stage = .screenCalibration
        engine.resetInteraction(); engine.resetRouting()
        onChange?()
        return true
    }

    public func cancelScreenCalibration() {
        screenCalibration?.cancel()
        screenCalibration = nil
        stage = .idle
        onChange?()
    }

    private func driveScreenCalibration(_ frame: HandFrame) {
        guard let session = screenCalibration else { return }
        var hand: TrackedHand?, pointing = false
        if frame.hands.count == 1 {
            hand = frame.hands[0]
            pointing = SpatialHandGeometry(image: hand!.image, world: hand!.world).sample()?.pose == .point
        }
        let face = latestFace.flatMap { frame.time - $0.time <= Self.calibrationFaceMaximumAge ? $0 : nil }
        session.observe(time: frame.time, face: face, hand: hand, pointing: pointing)
    }

    private func screenCalibrationChanged() {
        guard let session = screenCalibration else { return }
        switch session.phase {
        case .finished:
            guard let model = session.solution?.model else { return }
            spatial.save(model)
            screenCalibration = nil
            stage = .idle
            attachResolver(model)
            notice = "Screens placed. Pointing follows your eyes now."
        case .cancelled:
            screenCalibration = nil
            stage = .idle
        case .failed(let failure):
            notice = ScreenCalibrationSession.describe(failure)
        case .pointing, .moveHead:
            break
        }
        onChange?()
    }

    // MARK: Pointing

    /// Loads the saved model for `cameraID` and puts the spatial pointer on the aim path, if the preference is spatial and the
    /// desktop still matches. False when there is nothing to load, so the four-point mapping stays in use.
    @discardableResult
    public func restoreSpatialPointing() -> Bool {
        guard pointingPreference == .spatial, let cameraID, let model = spatial.model(forCamera: cameraID) else {
            engine.aimResolver = nil; resolver = nil
            return false
        }
        let desktop = displays.displayIDs.compactMap { id in displays.bounds(of: id).map { (id: id, bounds: $0) } }
        guard model.matches(desktop: desktop) else {
            engine.aimResolver = nil; resolver = nil
            recalibrationHint = "Your screens moved since they were calibrated. Choose Where are your screens… to place them again."
            onRecalibrationNeeded?(recalibrationHint!)
            onChange?()
            return false
        }
        attachResolver(model)
        return true
    }

    /// Switches between spatial pointing and the four-point mapping, which stays as an explicit fallback.
    public func setPreference(_ preference: PointingPreference) {
        pointingPreference = preference
        spatial.preference = preference
        if preference == .fourPoint {
            engine.aimResolver = nil; resolver = nil
        } else {
            restoreSpatialPointing()
        }
        engine.resetInteraction()
        onChange?()
    }

    private func attachResolver(_ model: SpatialModel) {
        let desktop = Dictionary(uniqueKeysWithValues: displays.displayIDs.compactMap { id in displays.bounds(of: id).map { (id, $0) } })
        let resolver = SpatialAimResolver(model: model, desktop: desktop)
        resolver.onRecalibrationNeeded = { [weak self] reason in
            guard let self else { return }
            let hint = Self.describe(reason)
            self.notice = nil
            self.recalibrationHint = hint
            self.onRecalibrationNeeded?(hint)
            self.onChange?()
        }
        self.resolver = resolver
        recalibrationHint = nil
        engine.aimResolver = resolver
    }

    static func describe(_ reason: RecalibrationMonitor.Reason) -> String {
        switch reason {
        case .spotCheckDrift(let degrees): return String(format: "Aim checks are off by %.0f°. Choose Where are your screens… to calibrate again.", degrees)
        case .raysMissScreens: return "Pointing keeps landing beside your screens. If the camera or a screen moved, choose Where are your screens…"
        case .faceScaleChanged(let percent): return String(format: "Your face looks %.0f%% different (glasses on or off?). Choose Where are your screens… to calibrate again.", percent)
        }
    }

    /// Forgets the recalibration hint and the monitor's evidence, after the user recalibrated or chose to ignore it.
    public func dismissRecalibrationHint() {
        recalibrationHint = nil
        resolver?.acknowledgeRecalibration()
        onChange?()
    }

    /// One-target aim check: point at the centre of `displayID`, and the angle between the ray and the target is recorded as a
    /// spot check. `finished` gets the residual in degrees.
    public func beginAimCheck(displayID: DisplayID, finished: @escaping (Double) -> Void) {
        resolver?.beginSpotCheck(displayID: displayID, finished: finished)
    }

    // MARK: Voice confirm

    /// Bridges the voice pipeline's pending confirmation to the engine, which watches the hand for the answer. A key press
    /// or a timeout that settles the question first ends the engine's wait.
    private func pollConfirmation(at time: Double) {
        guard let confirmation = voiceConfirmation else { return }
        if confirmation.isWaiting, !engine.isAwaitingConfirmation, stage == .idle {
            engine.beginConfirmation(since: time) { [weak confirmation] answer, at in
                confirmation?.respond(answer == .confirmed ? .confirmed : .declined, at: at)
            }
        } else if !confirmation.isWaiting, engine.isAwaitingConfirmation {
            engine.endConfirmation()
        }
    }

}
