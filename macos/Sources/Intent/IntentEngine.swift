import Diagnostics
import Foundation
import Gestures
import Perception

/// Poses seen in one frame, one entry per detected hand.
public struct HandObservation {
    public let samples: [HandSample?]
    public var handCount: Int { samples.count }
    /// The sample when exactly one hand is visible and its pose resolved.
    public var sample: HandSample? { samples.count == 1 ? samples[0] : nil }
    /// One hand is visible but too little of it resolved to classify.
    public var isPartial: Bool { samples.count == 1 && samples[0] == nil }
}

/// How the aim point becomes a cursor position.
public enum CursorSmoothing: Equatable {
    /// The original single-pole filter, which moves the pointer only when a frame arrives.
    case legacy
    /// One Euro filtering, pointer acceleration and look-ahead, drawn at the display's refresh rate.
    case smooth(CursorSmoothingConfig)
}

/// Turns hand frames into commands. This is the gesture pipeline that used to live in
/// the app delegate: pose classification, two-hand and clap priority, display routing,
/// cursor filtering and holding, and the single-hand state machine. It has no AppKit
/// dependency; commands go to a `CommandExecutor` and feedback to an `IntentPresenter`.
public final class IntentEngine {
    public var layout: DisplayLayout
    public var latency: LatencyMonitor?
    unowned let context: IntentContext
    let executor: CommandExecutor
    unowned let presenter: IntentPresenter

    var machine = GestureMachine()
    var stark = StarkGestures()
    var starkEnabled = true
    /// How this person uses Tony Stark: grammar, accessibility options and their own pose thresholds. The default keeps
    /// every gesture on and adapts to nothing, which is how the engine behaved before profiles existed.
    public var profile = InteractionProfile.legacy {
        didSet {
            guard profile != oldValue else { return }
            applyProfile()
        }
    }
    private var poseAdapter = PoseAdapter(base: .standard)
    private var poseRun: (pose: Pose, since: Double)?
    private var stabilizers: [String: PoseStabilizer] = [:]
    private var lighting = LightingMonitor()
    private var tremor = TremorEstimator()
    private var dwell = DwellClicker()
    private var routeGains: [String: Double] = [:]
    private var appliedSmoothing: CursorSmoothingConfig?
    /// What the light looks like now, for the app to show advice and set exposure.
    public var lightingAssessment: LightingAssessment { lighting.assessment }
    /// The pose thresholds in force, including anything the adapter has learned.
    public var poseThresholds: PoseThresholds { poseAdapter.thresholds }
    private var legacyFilter = CursorFilter()
    private var smoother = CursorSmoother()
    /// How the aim point is smoothed. Changing it restarts aiming.
    public var smoothing: CursorSmoothing = .smooth(.standard) {
        didSet {
            guard smoothing != oldValue else { return }
            if case .smooth(let config) = smoothing { smoother.config = config; cursorTrack.configure(config.prediction) }
            appliedSmoothing = nil
            resetCursorFilters()
        }
    }
    /// The latest aim sample for a display-rate renderer. Empty unless smoothing is on and aiming.
    public let cursorTrack = CursorTrack()
    /// When true and smoothing is on, the engine leaves moving the pointer to a display-rate renderer that
    /// reads `cursor(at:)`, so camera frames and screen refreshes do not both move it.
    public var rendersCursorExternally = false
    /// Aims by something other than a route's four-point mapping, such as the spatial pointer. Routes stay as the fallback.
    public weak var aimResolver: AimResolver?
    /// Called for every click gesture the engine recognizes, live or in preview, with the screen point it is at.
    public var onClick: ((CGPoint) -> Void)?
    var confirm = ConfirmGesture()
    var confirmHandler: ((ConfirmAnswer, Double) -> Void)?
    var confirmDeadline = 0.0
    var lastPose: Pose?
    private var cursorHold = CursorHold()
    var activeRoute: Route?
    /// The active route was made from the spatial pointer's answer, not chosen from a saved calibration.
    var spatialActive = false
    var selector = RouteSelector()
    var observations: [String: (time: Double, hand: HandSample)] = [:]
    var lastPoint: CGPoint?
    private var lastAim: Point?
    private var dragAnchor: Point?
    private var dragAim: Point?
    var dragScreen: CGPoint?
    private var twoHandGesture = TwoHandGesture()
    private var doubleClap = DoubleClapGesture()
    private var twoHandCameraID: String?
    var timing = FrameTiming(captured: 0)

    public init(context: IntentContext, executor: CommandExecutor, presenter: IntentPresenter, layout: DisplayLayout) {
        self.context = context; self.executor = executor; self.presenter = presenter; self.layout = layout
        executor.browserCloseReport = { [weak self] message in self?.setCloseTabStatus(message) }
    }

    var live: Bool { context.isLive }

    /// The wedges the radial menu shows now, for help text and tests.
    public var radialMenuItems: [RadialMenuItem] { context.radialMenuItems }

    // MARK: Frames

    /// Runs one frame through the pipeline. `observed` is called first with the poses,
    /// so the app can feed setup guidance and calibration capture. When the context is
    /// calibrating, the frame stops there and no command can result.
    public func process(_ frame: HandFrame, observed: (HandObservation) -> Void = { _ in }) {
        timing = frame.timing
        timing.gestureStarted = MonotonicClock.now()
        defer {
            timing.gestureFinished = MonotonicClock.now()
            latency?.record(timing)
        }
        let cameraID = frame.source
        lighting.update(frame.light, at: frame.time)
        let measured = frame.hands.map { SpatialHandGeometry(image: $0.image, world: $0.world) }
        let features = measured.map { $0.features() }
        let samples = zip(measured, features).map { geometry, features in
            features.flatMap { f in
                geometry.sample(features: f, pinchThreshold: context.pinchSensitivity,
                                retainingPinch: frame.hands.count == 1 && machine.dragging && activeRoute?.cameraID == cameraID,
                                thresholds: poseAdapter.thresholds)
            }
        }
        let observation = HandObservation(samples: samples)
        observed(observation)
        if context.isCalibrating { return }
        var stabilizer = stabilizers[cameraID] ?? PoseStabilizer()
        stabilizer.hold = profile.compensatesLighting ? lighting.assessment.poseHold : 0
        stabilizer.gapFill = profile.compensatesLighting ? lighting.assessment.gapFill : 0
        var single = observation.sample
        var singleFeatures = features.count == 1 ? features[0] : nil
        if profile.accessibility.oneHanded, samples.count == 2 {
            // A second hand in view (the other one, a helper's) must not stop the first from working.
            let choice = samples.indices.first { samples[$0]?.pose == .point } ?? samples.indices.first { samples[$0] != nil }
            single = choice.flatMap { samples[$0] }; singleFeatures = choice.flatMap { features[$0] }
        }
        let stabilized = stabilizer.update(single, at: frame.time)
        stabilizers[cameraID] = stabilizer
        adapt(singleFeatures, pose: single?.pose, at: frame.time)
        if cameraID == (context.selectedCameraID ?? cameraID) {
            lastPose = samples.count == 1 ? stabilized?.pose : nil
            if confirmation(pose: lastPose, at: frame.time) { return }
        }
        var sample = stabilized
        var spatial: ResolvedAim?
        if let resolver = aimResolver, resolver.cameraID == cameraID {
            let index: Int? = sample?.pose != .point ? nil : frame.hands.count == 1 ? 0 : frame.hands.indices.first { samples[$0]?.pose == .point }
            spatial = resolver.resolve(frame: frame, handIndex: index)
        }
        let clapHands = frame.hands.enumerated().compactMap { index, hand in
            ClapHand(image: hand.image, pose: samples[index]?.pose, aspectRatio: frame.aspectRatio)
        }
        if starkEnabled, stark.radial.isOpen, samples.count == 2, !profile.accessibility.oneHanded { closeRadial(pushed: false) }
        if !profile.accessibility.oneHanded,
           twoHandsTakePriority(samples.map { $0?.pose }, clapHands: clapHands, aspect: frame.aspectRatio, cameraID: cameraID, at: frame.time) {
            observations.removeValue(forKey: cameraID)
            return
        }
        if starkEnabled {
            let chosen = profile.accessibility.oneHanded && samples.count == 2
                ? samples.indices.first { samples[$0]?.pose == .point } ?? samples.indices.first { samples[$0] != nil } : nil
            let palm: ClapHand? = (chosen ?? (frame.hands.count == 1 ? 0 : nil)).flatMap { index in
                ClapHand(image: frame.hands[index].image, pose: sample?.pose, aspectRatio: frame.aspectRatio)
            }
            if starkSingleHand(palm, cameraID: cameraID, at: frame.time) { return }
        }
        if let sample { observations[cameraID] = (frame.time, sample) }
        else { observations.removeValue(forKey: cameraID) }
        if let spatial, sample?.pose == .point, !machine.dragging, !machine.scrolling {
            if !spatialActive || activeRoute?.displayID != spatial.displayID {
                if activeRoute != nil { resetCursorFilters(); cursorHold.reset() }
                activeRoute = Route(cameraID: cameraID, displayID: spatial.displayID, mapping: Self.identity)
                spatialActive = true
                selector.reset()
            }
        } else if !machine.dragging, !machine.scrolling, sample?.pose == .point, !(spatialActive && activeRoute != nil && aimResolver != nil) {
            spatialActive = false
            let calibrations = context.routes
            let onlyDisplay = layout.ids.count == 1 && calibrations.count == 1
            let matches = calibrations.filter { route in
                guard let observation = observations[route.cameraID], frame.time - observation.time < 0.22,
                      observation.hand.pose == .point, let p = route.mapping.map(observation.hand.aim) else { return false }
                return onlyDisplay || ((-0.03...1.03).contains(p.x) && (-0.03...1.03).contains(p.y))
            }
            let selection = selector.update(matches: matches.map(\.id), at: frame.time,
                                            locked: cursorHold.isLocked, onlyDisplay: onlyDisplay)
            if selection != activeRoute?.id {
                resetInteraction()
                activeRoute = matches.first { $0.id == selection }
            }
            guard activeRoute != nil else {
                presenter.setGesture("POINT · \(live ? "LIVE" : "PREVIEW") · NO DISPLAY SELECTED")
                presenter.setStatus(matches.count > 1
                    ? "Pointing is ambiguous between screens or cameras. Reposition or recalibrate so each display has a distinct pointing region."
                    : matches.isEmpty ? "Aim inside a calibrated display region. If your hand is outside the camera view, control pauses."
                    : "Hold the point steady to select \(layout.displayName(matches[0].displayID))…")
                return
            }
        }
        if spatialActive, activeRoute != nil, aimResolver != nil, spatial == nil, sample?.pose == .point {
            presenter.setGesture("POINT · \(live ? "LIVE" : "PREVIEW") · AIMING OFF SCREEN")
            return
        }
        guard let route = activeRoute, route.cameraID == cameraID else {
            if activeRoute == nil { presenter.setGesture("DISARMED · \(sample?.pose.rawValue.uppercased() ?? "NO HAND") · \(live ? "LIVE" : "PREVIEW")") }
            return
        }
        cursorHold.observePose(sample?.pose, at: frame.time)
        if let spatial, let held = sample, held.pose == .point { sample = HandSample(pose: .point, aim: spatial.position, anchor: held.anchor) }
        if case .smooth = smoothing, let sample, sample.pose == .point, let mapped = route.mapping.map(sample.aim),
           let bounds = layout.bounds(of: route.displayID) {
            // Watched from the first pointing frame, not from arming, so a shake is known by the time the cursor moves.
            let width = CursorSmoothingConfig.standard.referenceWidth
            tremor.update(Point(min(1, max(0, mapped.x)) * width, min(1, max(0, mapped.y)) * width * bounds.height / bounds.width), at: frame.time)
        }
        let actions = machine.update(sample, at: frame.time)
        handle(actions, now: frame.time, handVisible: sample != nil)
        if !machine.armed && sample?.pose == .point {
            presenter.setStatus("Hold your pointing pose to arm the cursor on \(layout.displayName(route.displayID)).")
        }
        let mode: String
        if machine.scrolling { mode = "SCROLLING" }
        else if machine.dragging { mode = "GRABBING" }
        else if cursorHold.isLocked { mode = "TARGET HELD" }
        else { mode = machine.armed ? "ARMED" : "DISARMED" }
        presenter.setGesture("\(mode) · \(sample?.pose.rawValue.uppercased() ?? "NO HAND") · \(layout.displayName(route.displayID)) · \(live ? "LIVE" : "PREVIEW")")
    }

    /// Expires a stale hand or armed state. Call on a timer while cameras run.
    public func expire(at now: Double) {
        starkExpire(at: now)
        if !stark.radial.isOpen { handle(machine.expire(at: now), now: now) }
    }

    // MARK: Cursor

    /// Where the pointer should be drawn at `time`: the latest aim carried forward by the look-ahead.
    /// Nil when nothing is aimed, a window is being dragged, or smoothing is `.legacy`.
    public func cursor(at time: Double) -> CGPoint? {
        guard dragAnchor == nil else { return nil }
        return cursorTrack.position(at: time, maxAge: 0.3).map(layout.clamp)
    }

    /// Passes the aim through unchanged, for positions that are already fractions of a display.
    static let identity = Calibration(camera: [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)],
                                      desktop: [Point(0, 0), Point(1, 0), Point(1, 1), Point(0, 1)])!

    private func resetCursorFilters() {
        legacyFilter.reset(); smoother.reset(); cursorTrack.clear(); dwell.reset()
    }

    private func applyProfile() {
        poseAdapter = PoseAdapter(base: profile.pose.thresholds)
        poseRun = nil
        stabilizers.removeAll()
        dwell = DwellClicker(profile.accessibility.dwellClick ?? DwellConfig())
        appliedSmoothing = nil
        resetInteraction()
        machine = GestureMachine(options: profile.gestureOptions)
        stark = StarkGestures(timeScale: profile.gestureOptions.timeScale)
        starkEnabled = profile.gestureOptions.stark
        resetTwoHandGestures()
    }

    /// Lets the personal thresholds follow the hand: a pose held long enough to be deliberate teaches the adapter.
    private func adapt(_ features: PoseFeatures?, pose: Pose?, at now: Double) {
        guard profile.adaptsToUser, let features, let pose else { poseRun = nil; return }
        if poseRun?.pose != pose { poseRun = (pose, now); return }
        if now - poseRun!.since >= 0.35 { poseAdapter.observe(features, pose: pose) }
    }

    /// The smoothing settings now in force, tuned to this route's gain and to any tremor.
    private func smoothingConfig(for route: Route) -> CursorSmoothingConfig {
        guard case .smooth(let base) = smoothing else { return CursorSmoothingConfig.standard }
        let gainKey = spatialActive ? route.id + "|spatial" : route.id
        let gain = routeGains[gainKey] ?? { let g = route.mapping.gain(around: Point(0.5, 0.5)); routeGains[gainKey] = g; return g }()
        var level = 0.0
        switch profile.accessibility.stabilization {
        case .off: break
        case .auto: level = tremor.level
        case .strong: level = max(0.7, tremor.level)
        }
        let config = base.adapted(gain: gain, tremor: level, reduceMotion: profile.accessibility.reduceMotion)
        if config != appliedSmoothing {
            appliedSmoothing = config; smoother.config = config; cursorTrack.configure(config.prediction)
        }
        return config
    }

    // MARK: Resets

    public func resetTwoHandGestures() {
        twoHandGesture = TwoHandGesture()
        doubleClap.reset()
        executor.cancelBrowserClose()
        twoHandCameraID = nil
    }

    public func resetInteraction() {
        _ = machine.reset(); dwell.reset(); _ = executor.perform(.releaseWindow); resetCursorFilters(); presenter.hideTarget()
        cursorHold.reset()
        _ = executor.perform(.clearSelection)
        lastPoint = nil; lastAim = nil; dragAnchor = nil; dragAim = nil; dragScreen = nil
        activeRoute = nil
    }

    /// Forgets the selected display and per-camera hand history.
    public func resetRouting() {
        selector.reset(); observations.removeAll()
    }

    // MARK: Two hands

    private func twoHandsTakePriority(_ poses: [Pose?], clapHands: [ClapHand], aspect: Double, cameraID: String, at now: Double) -> Bool {
        let trackingPair = twoHandGesture.suppressesSingleHand(at: now) || doubleClap.suppressesOtherGestures(at: now) || stark.transform.isEngaged
        // Once a pair is seen, keep its camera even as the one-hand route resets.
        let commandCamera = trackingPair ? twoHandCameraID : activeRoute?.cameraID ?? context.selectedCameraID
        guard cameraID == commandCamera else { return trackingPair || poses.count == 2 }
        if twoHandCameraID != cameraID {
            resetTwoHandGestures()
            twoHandCameraID = cameraID
        }
        let clappedTwice = profile.gestureOptions.extraShortcuts && doubleClap.update(clapHands, at: now)
        if clappedTwice || doubleClap.suppressesOtherGestures(at: now) {
            // Clapping can briefly look like palms or fists as hands overlap.
            // It takes priority over browser-close and the other two-hand command.
            twoHandGesture = TwoHandGesture()
            executor.cancelBrowserClose()
            if !trackingPair {
                resetInteraction(); selector.reset(); observations.removeAll()
            }
            if clappedTwice {
                presenter.hideCloseTabStatus()
                handle([.missionControl], now: now)
            }
            let hint = clappedTwice || !doubleClap.inProgress ? "DOUBLE CLAP · MISSION CONTROL"
                : doubleClap.waitingForSecondClap ? "CLAP ONCE MORE" : "CLAPPING"
            presenter.setGesture("\(hint) · \(live ? "LIVE" : "PREVIEW")")
            return true
        }
        if starkEnabled, starkTransform(clapHands, aspect: aspect, at: now) {
            twoHandGesture = TwoHandGesture()
            executor.cancelBrowserClose()
            if !trackingPair {
                resetInteraction(); selector.reset(); observations.removeAll()
            }
            return true
        }
        let wasReadyToClose = twoHandGesture.readyCommand == .closeTab
        let action = twoHandGesture.update(poses, at: now)
        let readyToClose = twoHandGesture.readyCommand == .closeTab
        if readyToClose && !wasReadyToClose {
            if let candidate = live ? executor.prepareBrowserClose(at: now) : nil {
                setCloseTabStatus("\(candidate.name) selected. Close both hands to close \(candidate.closesWindow ? "this window and its tabs" : "the active tab").")
            } else {
                executor.forgetPreparedBrowserClose()
                setCloseTabStatus(live
                    ? "Click the Chrome tab you want to close, then close both hands."
                    : "Gesture armed. Close both hands into fists.")
            }
        } else if wasReadyToClose && !readyToClose && action != .closeTab {
            executor.forgetPreparedBrowserClose()
            setCloseTabStatus("Two fists weren’t recognized in time. Show both open palms and try again.")
        }
        guard twoHandGesture.suppressesSingleHand(at: now) else { return false }

        if !trackingPair {
            resetInteraction()
            selector.reset()
            observations.removeAll()
        }
        let hint: String
        if action == .closeTab {
            hint = "CLOSE TAB"
            finishTabClose()
        } else if action == .missionControl {
            hint = "MISSION CONTROL"
            handle([.missionControl], now: now)
        } else if poses.count < 2 {
            hint = "SHOW BOTH HANDS"
        } else if readyToClose {
            hint = "CLOSE BOTH HANDS"
        } else if twoHandGesture.readyCommand == .missionControl {
            hint = "OPEN BOTH PALMS"
        } else {
            hint = poses.map { $0?.rawValue.uppercased() ?? "UNCERTAIN" }.joined(separator: " + ")
        }
        let count = poses.count == 2 ? "TWO HANDS" : poses.count == 1 ? "ONE HAND" : "NO HANDS"
        presenter.setGesture("\(count) · \(hint) · \(live ? "LIVE" : "PREVIEW")")
        return true
    }

    private func finishTabClose() {
        defer { executor.forgetPreparedBrowserClose() }
        guard live else {
            setCloseTabStatus("Gesture recognized in preview. Live control is required to close a tab.")
            return
        }
        if case .failed(let message) = executor.perform(.closeBrowserTab) { setCloseTabStatus(message) }
        stampAction()
    }

    private func setCloseTabStatus(_ message: String) {
        presenter.setCloseTabStatus("Close tab • \(message)")
    }

    // MARK: Single hand

    /// Marks the current frame as having produced an action. In preview this is the
    /// moment the command would have been sent, so latency can be measured without live control.
    func stampAction() { timing.actionDispatched = MonotonicClock.now() }

    private func aim(_ point: Point, at now: Double) {
        guard let route = activeRoute, let mapped = route.mapping.map(point), let r = layout.bounds(of: route.displayID) else { return }
        let bounded = Point(min(1, max(0, mapped.x)), min(1, max(0, mapped.y)))
        var estimate: CursorEstimate?
        let filtered: Point
        switch smoothing {
        case .legacy:
            filtered = legacyFilter.update(bounded, at: now)
        case .smooth:
            let config = smoothingConfig(for: route)
            let aspect = r.height / r.width
            let e = smoother.update(bounded, aspect: aspect, at: now)
            estimate = e
            filtered = e.position
        }
        let proposed = layout.clamp(CGPoint(x: r.minX + filtered.x * (r.width - 1),
                                            y: r.minY + filtered.y * (r.height - 1)))
        let wasLocked = cursorHold.isLocked
        let held = cursorHold.update(Point(Double(proposed.x), Double(proposed.y)), at: now)
        let target = CGPoint(x: held.x, y: held.y)
        lastPoint = target
        if let estimate {
            let lead = cursorHold.isLocked ? CGPoint.zero : CGPoint(x: estimate.lead.x * (r.width - 1), y: estimate.lead.y * (r.height - 1))
            let held = cursorHold.isLocked
            cursorTrack.update(position: target, velocity: lead, deceleration: held ? 0 : estimate.deceleration * (r.width - 1),
                               leadLimit: estimate.leadLimit * (r.width - 1),
                               lag: held ? 0 : estimate.lag, at: now)
        }
        if !wasLocked || !cursorHold.isLocked { lastAim = point }
        if profile.accessibility.dwellClick != nil, machine.armed {
            let radius = dwell.config.radius * max(0.5, r.width / 2560)
            if dwell.update(Point(Double(target.x), Double(target.y)), radius: radius, at: now) { handle([.click], now: now) }
        }
        if !wasLocked && cursorHold.isLocked {
            presenter.setStatus("Target held. Open your palm to click here. The cursor stays held until you return to a clear pointing pose.")
        } else if wasLocked && !cursorHold.isLocked {
            presenter.setStatus("Aiming again. Hold steady for two seconds to keep the target in place, then open your palm to click.")
        }
        let mode = cursorHold.isLocked ? "TARGET HELD" : dwell.progress > 0.2 ? "CLICKING \(Int(dwell.progress * 100))%" : live ? "LIVE" : "PREVIEW"
        presenter.showTarget(at: target, message: "\(layout.displayName(route.displayID))\n\(mode)", live: live)
        if live, !(rendersCursorExternally && estimate != nil) { _ = executor.perform(.moveCursor(target)) }
        stampAction()
    }

    private func handle(_ actions: [GestureAction], now: Double, handVisible: Bool = false) {
        for action in actions {
            switch action {
            case .armed:
                presenter.setStatus("Armed for \(activeRoute.map { layout.displayName($0.displayID) } ?? "display"). Point to aim, then open your palm to click.")
            case .disarmed:
                _ = executor.perform(.releaseWindow); resetCursorFilters(); presenter.hideTarget()
                cursorHold.reset()
                _ = executor.perform(.clearSelection)
                lastPoint = nil; lastAim = nil; dragAnchor = nil; dragAim = nil; dragScreen = nil
                activeRoute = nil; selector.reset()
                presenter.setGesture("DISARMED · \(live ? "LIVE" : "PREVIEW")")
                presenter.setStatus("Disarmed. Hold a pointing gesture to arm again.")
            case .cursor(let point): aim(point, at: now)
            case .scrollStarted:
                _ = executor.perform(.clearSelection)
                guard let target = lastPoint else {
                    presenter.setStatus("Point inside the page or window you want to scroll first.")
                    continue
                }
                let isLive = live
                presenter.showTarget(at: target, message: isLive ? "SCROLL" : "PREVIEW SCROLL", live: isLive)
                presenter.setStatus("Move your hand up or down while both fingers are raised.")
            case .scroll(let pixels):
                if live, let target = lastPoint { _ = executor.perform(.scroll(pixels, at: target)) }
                stampAction()
            case .scrollEnded:
                presenter.hideTarget()
                resetCursorFilters()
                presenter.setStatus("Scroll ended. Point to aim again.")
            case .click, .selectWindow:
                guard let target = lastPoint else {
                    presenter.setStatus("Point at the spot you want to click first.")
                    continue
                }
                let isLive = live
                let selectsWindow = action == .selectWindow
                onClick?(target)
                if isLive { presenter.hideTarget() }
                if isLive, case .failed(let message) = executor.perform(.click(at: target, selectWindow: selectsWindow)) {
                    presenter.setStatus(message)
                    continue
                }
                stampAction()
                presenter.showTarget(at: target, message: isLive ? "CLICK" : "PREVIEW CLICK", live: isLive)
                let clickMessage = isLive ? "Clicked at your last pointing position." : "Preview click at your last pointing position."
                presenter.setStatus(selectsWindow ? clickMessage + " Close your palm to minimize the selected window." : clickMessage)
            case .minimizeSelectedWindow:
                defer { stampAction() }
                if live {
                    if case .failed(let reason) = executor.perform(.minimizeSelectedWindow) {
                        presenter.setStatus(reason)
                    } else {
                        presenter.hideTarget()
                        presenter.setStatus("Minimized the selected window.")
                    }
                } else {
                    if let target = lastPoint { presenter.showTarget(at: target, message: "PREVIEW MINIMIZE", live: false) }
                    presenter.setStatus("Preview minimize at your last pointing position.")
                }
            case .missionControl:
                if live { _ = executor.perform(.missionControl) }
                stampAction()
                presenter.setStatus(live ? "Opened Mission Control." : "PREVIEW: recognized your Mission Control gesture.")
            case .grab(let anchor):
                guard let target = lastPoint, let lastAim else {
                    presenter.setStatus("Point at a window before pinching."); continue
                }
                dragAnchor = anchor; dragAim = lastAim; dragScreen = target; resetCursorFilters()
                cursorHold.reset()
                if live, case .failed(let error) = executor.perform(.grabWindow(at: target)) { presenter.setStatus(error) }
                else { presenter.setStatus(live ? "Window grabbed. Move your hand; open the pinch to drop." : "PREVIEW: grabbed target. Move your pinched hand to test the drag.") }
                stampAction()
                starkWindowLifted(at: target, now: now)
            case .drag(let anchor):
                guard let route = activeRoute, let r = layout.bounds(of: route.displayID),
                      let start = dragAnchor, let reference = dragAim, let screen = dragScreen,
                      let mappedStart = route.mapping.map(reference),
                      let mappedNow = route.mapping.map(Point(reference.x + anchor.x - start.x, reference.y + anchor.y - start.y)) else { continue }
                let delta = Point(mappedNow.x - mappedStart.x, mappedNow.y - mappedStart.y)
                let filtered: Point
                switch smoothing {
                case .legacy: filtered = legacyFilter.update(delta, at: now)
                case .smooth: filtered = smoother.smooth(delta, aspect: r.height / r.width, at: now)
                }
                let followed = CGPoint(x: screen.x + filtered.x * r.width, y: screen.y + filtered.y * r.height)
                let target = layout.clamp(followed)
                presenter.showTarget(at: target, message: live ? "GRAB" : "PREVIEW GRAB", live: live)
                starkWindowMoved(to: target, hand: followed, now: now)
                if live {
                    _ = executor.perform(.moveCursor(target))
                    if case .failed(let error) = executor.perform(.dragWindow(to: target)) { presenter.setStatus(error) }
                }
                stampAction()
            case .release:
                starkWindowReleased(handVisible: handVisible)
                _ = executor.perform(.releaseWindow); dragAnchor = nil; dragAim = nil; dragScreen = nil
                resetCursorFilters(); presenter.hideTarget(); lastPoint = nil; lastAim = nil
            }
        }
    }
}
