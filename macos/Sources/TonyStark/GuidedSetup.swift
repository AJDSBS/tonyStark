import AppKit
import AVFoundation
import AppCore
import Diagnostics
import Gestures
import Onboarding
import Perception
import Settings
import Spatial

/// The small floating card that guides first-run setup and "where are your screens": the step, what to do, how far along it is,
/// and the buttons that skip or leave. The targets themselves are drawn on the screen by the app's `TargetOverlay`.
final class GuidedSetupWindow {
    private unowned let app: AppDelegate
    private let panel: NSPanel
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let hold = NSProgressIndicator()
    private let skipButton = NSButton(title: "Skip", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel setup", target: nil, action: nil)
    private var messageToken = 0
    /// True while the card shows a setup step, false while it shows a short message that fades by itself.
    private(set) var showsSteps = false

    init(app: AppDelegate) {
        self.app = app
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 230), styleMask: [.titled, .utilityWindow, .hudWindow],
                        backing: .buffered, defer: false)
        panel.title = "Tony Stark setup"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 13)
        noteLabel.font = .systemFont(ofSize: 12); noteLabel.textColor = .systemOrange
        for bar in [progress, hold] { bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = 1 }
        skipButton.target = app; skipButton.action = #selector(AppDelegate.skipGuidedStep)
        cancelButton.target = app; cancelButton.action = #selector(AppDelegate.cancelGuidedSetup)
        let buttons = NSStackView(views: [skipButton, cancelButton])
        buttons.orientation = .horizontal; buttons.spacing = 10
        let stack = NSStackView(views: [titleLabel, detailLabel, progress, hold, noteLabel, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        panel.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            progress.widthAnchor.constraint(equalToConstant: 384), hold.widthAnchor.constraint(equalToConstant: 384),
            titleLabel.widthAnchor.constraint(equalToConstant: 384), detailLabel.widthAnchor.constraint(equalToConstant: 384),
            noteLabel.widthAnchor.constraint(equalToConstant: 384)
        ])
        if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 450, y: screen.visibleFrame.maxY - 270))
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// `hold` is nil when the step has no hold-still bar; `skipTitle` is nil when it cannot be skipped.
    func show(title: String, detail: String, note: String?, progress value: Double, hold holdValue: Double?, skipTitle: String?) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        noteLabel.stringValue = note ?? ""
        noteLabel.isHidden = note == nil
        progress.doubleValue = value
        hold.isHidden = holdValue == nil
        hold.doubleValue = holdValue ?? 0
        skipButton.isHidden = skipTitle == nil
        skipButton.title = skipTitle ?? "Skip"
        progress.isHidden = false
        cancelButton.isHidden = false
        showsSteps = true
        messageToken += 1
        panel.orderFrontRegardless()
    }

    /// A result the person needs to read (screens placed, the aim check, a recalibration hint), shown for `seconds` and then removed.
    func showMessage(title: String, detail: String, seconds: Double = 10) {
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        noteLabel.isHidden = true; progress.isHidden = true; hold.isHidden = true
        skipButton.isHidden = true; cancelButton.isHidden = true
        showsSteps = false
        messageToken += 1
        let token = messageToken
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.messageToken == token else { return }
            self.hide()
        }
    }

    func hide() { panel.orderOut(nil); showsSteps = false }
}

/// First-run setup, "where are your screens", the pointing choice and the aim check. The guided flow replaces the four-target
/// setup as the first thing a new user sees; the four-target calibration stays in the Setup menu as an explicit fallback.
extension AppDelegate {
    func makeSetupMenu() -> NSMenu {
        let menu = NSMenu(title: "Setup")
        for (title, action) in [("Guided setup…", #selector(beginGuidedSetup)), ("Set up owner voice…", #selector(showVoiceSetup)),
                                ("Where are your screens…", #selector(chooseScreenCalibration)), ("Check my aim", #selector(checkAim))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        menu.addItem(.separator())
        let pointing = NSMenuItem(title: "Pointing", action: nil, keyEquivalent: "")
        let choices = NSMenu(title: "Pointing")
        choices.delegate = self
        for choice in PointingPreference.allCases {
            let item = NSMenuItem(title: choice.title, action: #selector(choosePointing(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = choice.rawValue; choices.addItem(item)
        }
        pointing.submenu = choices
        menu.addItem(pointing)
        let fallback = NSMenuItem(title: "Four-target calibration (fallback)…", action: #selector(beginCalibration), keyEquivalent: "")
        fallback.target = self
        menu.addItem(fallback)
        return menu
    }

    func makeHelpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        let item = NSMenuItem(title: "Gestures, voice and plugins", action: #selector(showHelp), keyEquivalent: "?")
        item.target = self
        menu.addItem(item)
        return menu
    }

    func refreshPointingMenu(_ menu: NSMenu) {
        for item in menu.items {
            guard let raw = item.representedObject as? String else { continue }
            item.state = raw == session.preference.rawValue ? .on : .off
        }
    }

    @objc func showHelp() {
        let window = helpWindow ?? HelpWindow()
        helpWindow = window
        window.show(lines: helpLines)
    }

    /// Wires the session to the app: the permission and camera checks it asks, the screens it reads, and the windows it drives.
    func connectSession() {
        session.accessibilityGranted = { [unowned self] in self.control.isTrusted }
        session.cameraRunning = { [unowned self] in self.running && self.cameraReady }
        session.voiceConfirmation = voice.confirmation
        session.onChange = { [weak self] in self?.sessionChanged() }
        session.onRecalibrationNeeded = { [weak self] hint in self?.flash("Aim may be off", hint) }
        session.onOnboardingFinished = { [weak self] result in
            guard let self else { return }
            self.interaction = result.profile
            self.saved = self.calibrationStore.load()
            self.previewConfirmed = true
            self.restoreCalibration()
            self.setup.liveToggle.state = .on
            self.changeLive()
        }
    }

    /// Says something the person must read, on the card and in the status line (the controller window may be hidden).
    func flash(_ title: String, _ detail: String) {
        statusLabel.stringValue = detail
        guard !guided.showsSteps else { return }
        guided.showMessage(title: title, detail: detail)
    }

    /// Tells the session which camera serves the pointer and loads the saved screen model for it.
    func syncSessionCamera() {
        session.cameraID = selectedCameraID
        session.cameraMountDisplayID = cameraMountDisplayID
        let size = governorResolution
        session.intrinsics = .assumed(width: Double(size.width), height: Double(size.height))
        session.restoreSpatialPointing()
    }

    private var cameraMountDisplayID: CGDirectDisplayID? {
        let index = cameraPicker.indexOfSelectedItem
        guard devices.indices.contains(index), devices[index].deviceType == .builtInWideAngleCamera else { return nil }
        return desktop.ids.first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func geometry(of id: CGDirectDisplayID) -> DisplayGeometry? {
        let sizes = QuartzDisplaySizes()
        guard let bounds = sizes.bounds(of: id) else { return nil }
        let reported = sizes.reportedSizeMM(of: id)
        return DisplayGeometry(widthPoints: bounds.width, heightPoints: bounds.height, widthMM: reported?.width, heightMM: reported?.height)
    }

    @objc func beginGuidedSetup() {
        guard selectedCameraID != nil, let display = selectedDisplayID, let geometry = geometry(of: display) else {
            statusLabel.stringValue = "Connect a camera and a display before guided setup."
            return
        }
        pause()
        accessibilityRequested = false
        if !running { startCameras() }
        syncSessionCamera()
        setup.window.orderOut(nil)
        session.beginOnboarding(display: geometry, displayID: display, now: MonotonicClock.now())
    }

    @objc func chooseScreenCalibration() {
        guard running, cameraReady else { statusLabel.stringValue = "Start the camera before placing your screens."; return }
        resumeLiveAfterSetup = liveEnabled
        pause()
        syncSessionCamera()
        session.setPreference(.spatial)
        guard session.beginScreenCalibration(now: MonotonicClock.now()) else {
            statusLabel.stringValue = "No camera or display to calibrate."
            return
        }
    }

    @objc func skipGuidedStep() {
        if session.stage == .onboarding {
            if session.onboarding?.step == .permissions { requestAccessibility() }
            else { session.skipPractice(now: MonotonicClock.now()) }
            return
        }
        guard let calibration = session.screenCalibration else { return }
        if case .failed = calibration.phase { _ = session.beginScreenCalibration(now: MonotonicClock.now()) }
        else { calibration.skipTarget() }
    }

    @objc func cancelGuidedSetup() {
        switch session.stage {
        case .onboarding: session.cancelSetup()
        case .screenCalibration: session.cancelScreenCalibration()
        case .idle: break
        }
        setup.show()
    }

    @objc func checkAim() {
        guard session.isSpatialActive, let display = selectedDisplayID, let bounds = desktop.bounds(of: display) else {
            statusLabel.stringValue = "Place your screens first (Setup, Where are your screens…)."
            return
        }
        aimCheckActive = true
        overlay.show(at: CGPoint(x: bounds.midX, y: bounds.midY), message: "AIM CHECK · POINT HERE", live: false)
        flash("Check my aim", "Point at the target in the middle of the screen and hold still.")
        session.beginAimCheck(displayID: display) { [weak self] degrees in
            guard let self, self.aimCheckActive else { return }
            self.aimCheckActive = false
            self.overlay.hide()
            self.flash("Aim check", String(format: "Your pointing is %.1f° from the target.", degrees))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.aimCheckActive else { return }
            self.aimCheckActive = false
            self.overlay.hide()
            self.flash("Aim check", "No reading. Point at the target with one finger and hold still, then try again.")
        }
    }

    @objc func choosePointing(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = PointingPreference(rawValue: raw) else { return }
        syncSessionCamera()
        session.setPreference(choice)
        statusLabel.stringValue = choice == .spatial && !session.isSpatialActive
            ? "Pointing follows your eyes once your screens are placed (Setup, Where are your screens…). Until then the four-point mapping is used."
            : "Pointing: \(choice.title)."
    }

    /// Redraws the guide card and the target on the screen after the session changed.
    func sessionChanged() {
        saved = calibrationStore.load()
        switch session.stage {
        case .onboarding:
            guard let onboarding = session.onboarding else { return }
            let prompt = onboarding.prompt
            if onboarding.step == .permissions, !accessibilityRequested, !control.isTrusted {
                accessibilityRequested = true
                requestAccessibility()
            }
            let skipTitle: String? = onboarding.step == .practice ? "Skip practice" : onboarding.step == .permissions ? "Open Accessibility settings" : nil
            guided.show(title: prompt.title, detail: prompt.detail, note: onboarding.hints.last ?? onboarding.lightingAdvice,
                        progress: prompt.progress, hold: nil, skipTitle: skipTitle)
            drawTarget(prompt.target.flatMap { target in selectedDisplayID.map { (displayID: $0, position: target) } }, caption: prompt.title.uppercased())
        case .screenCalibration:
            guard let calibration = session.screenCalibration else { return }
            guided.show(title: "Where are your screens", detail: calibration.instruction, note: calibration.hint,
                        progress: calibration.progress, hold: calibration.holdProgress, skipTitle: skipTitle(for: calibration.phase))
            drawTarget(calibration.target, caption: "POINT HERE")
        case .idle:
            if guided.showsSteps {
                guided.hide(); overlay.hide()
                if resumeLiveAfterSetup { resumeLiveAfterSetup = false; setup.liveToggle.state = .on; changeLive() }
            }
        }
        if let hint = session.recalibrationHint {
            statusLabel.stringValue = hint
        } else if let notice = session.notice, notice != lastNotice {
            lastNotice = notice
            flash("Tony Stark", notice)
        }
        restoreCalibration()
    }

    private func skipTitle(for phase: ScreenCalibrationSession.Phase) -> String? {
        switch phase {
        case .pointing: return "Skip this target"
        case .failed: return "Try again"
        default: return nil
        }
    }

    private func drawTarget(_ target: (displayID: UInt32, position: Point)?, caption: String) {
        guard let target, let bounds = desktop.bounds(of: target.displayID) else { overlay.hide(); return }
        overlay.show(at: CGPoint(x: bounds.minX + target.position.x * bounds.width, y: bounds.minY + target.position.y * bounds.height),
                     message: caption, live: false)
    }
}
