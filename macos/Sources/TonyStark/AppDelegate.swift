import AppKit
import AVFoundation
import Actions
import AppCore
import Diagnostics
import Gestures
import HUD
import HologramUI
import Intent
import Perception
import Plugins
import Settings
import Spatial
import Updates
import Voice
import VoiceMac

/// The composition root. It builds the modules, wires them together, and owns the
/// session: which cameras run, whether live control is on, and where setup stands.
/// Gesture decisions live in Intent, desktop control in Actions, and screens in HUD.
final class AppDelegate: NSObject, NSApplicationDelegate, IntentContext {
    private var cameras: [String: Camera] = [:]
    private let hud = HUDPresenter()
    let holo = HologramHUD()
    var hologramSettings = HologramSettings()
    private lazy var viewingAngle = ViewingAngleHUD(hud: hud, hologram: holo)
    private let debug = DebugTools()
    private let updates = UpdatesMenu()
    let diagnostics = DiagnosticsController()
    let calibrationStore = CalibrationStore()
    let profileStore = ProfileStore()
    var interaction = InteractionProfile.standard
    var desktop = Desktop()
    private(set) lazy var control = DesktopActions(isLive: { [unowned self] in self.live })
    private lazy var pluginEffects = AppPluginEffects(status: { [unowned self] in self.statusLabel })
    /// Everything built from the portable modules: the plugin host and executor, the gesture engine, and the session that joins
    /// onboarding, "where are your screens", spatial pointing, voice presence and the confirm gesture to them. The headless
    /// app-path test builds the same object.
    private(set) lazy var composition = AppComposition(
        context: self, commands: control, presenter: HologramPresenter(wrapping: hud, hud: holo), layout: desktop,
        displays: QuartzDisplaySizes(), store: UserDefaults.standard, effects: pluginEffects,
        desktopSignature: { [unowned self] in self.desktop.signature })
    var engine: IntentEngine { composition.engine }
    var session: AppSession { composition.session }
    var pluginRegistry: PluginRegistry { composition.registry }
    private(set) lazy var voice = VoiceController(executor: composition.voiceExecutor)
    lazy var guided = GuidedSetupWindow(app: self)
    var helpWindow: HelpWindow?
    var aimCheckActive = false
    var resumeLiveAfterSetup = false
    var accessibilityRequested = false
    var lastNotice: String?
    private lazy var voiceMenu = VoiceMenu(voice: voice, status: { [unowned self] in self.statusLabel })
    lazy var setup = SetupWindow(actions: self, hud: hud)

    var saved: [SavedCalibration] = []
    private(set) var running = false
    private var startedAt = 0.0
    var frames: [CalibrationFrame] = []
    private(set) var cameraReady = false
    private var poseSeen: Pose?
    private var poseSeenAt = 0.0
    private var partialHand = false
    private var previewHandCount = 0
    private var cameraProblem = ""
    var captureNote = ""
    var previewConfirmed = false
    private(set) var liveEnabled = false
    var calibrationCamera: [Point] = []
    var calibrating = false
    var captureDeadline: Double?
    private var timer: Timer?
    private let displayLoop = DisplayLoop()
    private let power = PowerMonitor()
    private var governor = QualityGovernor(requested: AppDelegate.requestedResolution)
    private var lastRendered: CGPoint?
    private var globalKeys: Any?
    private var localKeys: Any?
    private var screenObserver: NSObjectProtocol?
    private var cameraObservers: [NSObjectProtocol] = []
    private var statusItem: NSStatusItem!
    var devices: [AVCaptureDevice] = []

    // MARK: Conveniences over the window and HUD

    var cameraPicker: NSPopUpButton { setup.cameraPicker }
    var displayPicker: NSPopUpButton { setup.displayPicker }
    var statusLabel: NSTextField { hud.statusLabel }
    var overlay: TargetOverlay { hud.overlay }
    var calibrationLabel: NSTextField { setup.calibrationLabel }

    // MARK: IntentContext

    var isLive: Bool { live }
    var isCalibrating: Bool { calibrating }
    var pinchSensitivity: Double { setup.sensitivity.doubleValue }
    var routes: [Route] { availableCalibrations.map(\.route) + session.provisionalRoutes }
    var radialMenuItems: [RadialMenuItem] { composition.radialMenuItems }
    var helpLines: [String] { composition.voiceEnabled = voice.isEnrolled; return composition.helpLines() }
    var selectedCameraID: String? {
        let index = cameraPicker.indexOfSelectedItem
        return devices.indices.contains(index) ? devices[index].uniqueID : nil
    }
    var live: Bool { liveEnabled && control.isTrusted && !calibrating }
    var governorResolution: CaptureResolution { governor.quality.resolution }

    /// 640 × 480 unless the user opts in to 720p with `defaults write tech.studyd.tonystark.gestures captureResolution hd720`.
    /// A 720p picture has a different field of view, so calibrate again after switching.
    private static var requestedResolution: CaptureResolution {
        CaptureResolution(rawValue: UserDefaults.standard.string(forKey: "captureResolution") ?? "") ?? .vga
    }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let automationOptions = AutomationSmokeOptions.parse()
        if automationOptions != nil { automationTrace("didFinishLaunching") }
        diagnostics.start()
        diagnostics.latency = { [weak self] in self?.debug.latency.snapshot() }
        diagnostics.displayCount = { [weak self] in self?.desktop.ids.count ?? 0 }
        diagnostics.cameraCount = { [weak self] in self?.devices.count ?? 0 }
        diagnostics.updateChannel = { UpdateChannelStore().channel.rawValue }
        diagnostics.report = { [weak self] message in self?.statusLabel.stringValue = message }
        saved = calibrationStore.load()
        interaction = profileStore.loadOrDefault(hasEarlierCalibration: !saved.isEmpty)
        engine.profile = interaction
        engine.latency = debug.latency
        connectSession()
        voice.grammarRules = { [unowned self] in self.composition.pluginGrammarRules }
        voice.controlSurface = { [unowned self] action in self.performVoiceControl(action) }
        voice.onHologram = { [unowned self] event in self.composition.presenter.hologram(event) }
        voice.lips = session.mouth
        hologramSettings = HologramSettingsStore().load()
        applyHologramSettings()
        pluginRegistry.grants = automationOptions?.pluginPath == nil ? PluginGrantStore().load() : PluginGrants()
        if automationOptions != nil { automationTrace("before plugin discovery") }
        let discoveryFolder = automationOptions?.pluginPath.map(URL.init(fileURLWithPath:)) ?? Self.pluginsFolder
        pluginRegistry.discover(in: discoveryFolder)
        if automationOptions != nil { automationTrace("before display loop") }
        engine.rendersCursorExternally = true
        hud.ringFollowsDisplayLoop = true
        displayLoop.onRefresh = { [weak self] now in self?.refreshCursor(at: now) }
        displayLoop.start()
        power.onChange = { [weak self] in self?.updateCaptureQuality() }
        debug.report = { [weak self] message in self?.statusLabel.stringValue = message }
        debug.session = { [weak self] in self?.replaySession() }
        buildMenu()
        if automationOptions != nil { automationTrace("before camera discovery") }
        devices = Camera.devices
        if automationOptions != nil { automationTrace("after camera discovery") }
        cameraPicker.addItems(withTitles: devices.map(\.localizedName))
        if devices.isEmpty { cameraPicker.addItem(withTitle: "No camera found"); setup.startButton.isEnabled = false }
        displayPicker.addItems(withTitles: desktop.ids.map(desktop.displayName))
        if let index = devices.firstIndex(where: { $0.uniqueID == saved.first?.cameraID }) { cameraPicker.selectItem(at: index) }
        restoreCalibration()
        globalKeys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.escapePressed() }
        }
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.escapePressed(); return nil }
            if event.keyCode == 49, self?.calibrating == true, !event.isARepeat {
                self?.captureTarget(); return nil
            }
            return event
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.pause()
            self.stopCameras()
            self.desktop = Desktop()
            self.engine.layout = self.desktop
            self.displayPicker.removeAllItems()
            self.displayPicker.addItems(withTitles: self.desktop.ids.map(self.desktop.displayName))
            self.restoreCalibration()
            self.syncSessionCamera()
            self.statusLabel.stringValue = "Display arrangement changed. Check or repeat calibration before enabling control."
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cameraObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshCameras()
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        updateGuide()
        voiceMenu.start()
        if saved.isEmpty, !devices.isEmpty { beginGuidedSetup() } else { setup.show() }
        if let automationOptions { automationTrace("scheduling report"); scheduleAutomationSmoke(automationOptions) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        control.release(); cameras.values.forEach { $0.stop() }; timer?.invalidate(); displayLoop.stop()
        debug.stopRecording()
        if let globalKeys { NSEvent.removeMonitor(globalKeys) }
        if let localKeys { NSEvent.removeMonitor(localKeys) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        cameraObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "hand.point.up.left.fill", accessibilityDescription: "Tony Stark")
        let menu = NSMenu()
        for (title, action, key) in [("Show controller", #selector(showWindow), ""), ("Pause control", #selector(pause), ""), ("Quit Tony Stark", #selector(quit), "q")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
        }
        updates.insertItems(into: menu, at: 2)
        statusItem.menu = menu
        let menuBar = NSMenu()
        let applicationMenu = NSMenuItem(title: "Tony Stark", action: nil, keyEquivalent: "")
        applicationMenu.submenu = menu.copy() as? NSMenu
        menuBar.addItem(applicationMenu)
        let accessibilityMenu = NSMenuItem(title: "Accessibility", action: nil, keyEquivalent: "")
        accessibilityMenu.submenu = makeAccessibilityMenu()
        menuBar.addItem(accessibilityMenu)
        let hologramMenu = NSMenuItem(title: "Hologram", action: nil, keyEquivalent: "")
        hologramMenu.submenu = makeHologramMenu()
        menuBar.addItem(hologramMenu)
        let setupMenu = NSMenuItem(title: "Setup", action: nil, keyEquivalent: "")
        setupMenu.submenu = makeSetupMenu()
        menuBar.addItem(setupMenu)
        let pluginsMenu = NSMenuItem(title: "Plugins", action: nil, keyEquivalent: "")
        pluginsMenu.submenu = makePluginsMenu()
        menuBar.addItem(pluginsMenu)
        let voiceMenuItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voiceMenuItem.submenu = voiceMenu.makeMenu()
        menuBar.addItem(voiceMenuItem)
        let debugMenu = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        debugMenu.submenu = debug.makeMenu()
        menuBar.addItem(debugMenu)
        let diagnosticsMenu = NSMenuItem(title: "Diagnostics", action: nil, keyEquivalent: "")
        diagnosticsMenu.submenu = diagnostics.makeMenu()
        menuBar.addItem(diagnosticsMenu)
        let helpMenu = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        helpMenu.submenu = makeHelpMenu()
        menuBar.addItem(helpMenu)
        NSApp.mainMenu = menuBar
        NSApp.helpMenu = helpMenu.submenu
    }

    /// The screens and calibration a replay needs to reproduce the current session.
    private func replaySession() -> ReplaySession? {
        guard let cameraID = selectedCameraID else { return nil }
        return ReplaySession(layout: StaticDisplayLayout(layout: desktop), routes: routes,
                             selectedCameraID: cameraID, pinchSensitivity: pinchSensitivity)
    }

    // MARK: Setup guide

    func updateGuide() {
        setup.update(GuideState(
            now: MonotonicClock.now(), poseSeen: poseSeen, poseSeenAt: poseSeenAt, previewHandCount: previewHandCount,
            partialHand: partialHand, calibrating: calibrating, capturedTargets: calibrationCamera.count,
            captureDeadline: captureDeadline, captureNote: captureNote, noCameras: devices.isEmpty,
            noCalibrations: availableCalibrations.isEmpty, hasSelectedCalibration: selectedCalibration != nil,
            trusted: control.isTrusted, liveEnabled: liveEnabled, live: live, running: running,
            cameraReady: cameraReady, previewConfirmed: previewConfirmed, cameraProblem: cameraProblem, voiceStatus: voiceMenu.statusLine))
    }

    @objc func advanceSetup() {
        if calibrating { captureTarget() }
        else if !running {
            if [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            } else { toggleCamera() }
        } else if !cameraReady { return }
        else if selectedCalibration == nil { beginCalibration() }
        else if !previewConfirmed { previewConfirmed = true }
        else if !control.isTrusted { requestAccessibility() }
        else if !live { setup.liveToggle.state = .on; changeLive() }
        else { pause() }
        updateGuide()
    }

    // MARK: Cameras and displays

    var selectedDisplayID: CGDirectDisplayID? {
        let index = displayPicker.indexOfSelectedItem
        return desktop.ids.indices.contains(index) ? desktop.ids[index] : nil
    }
    var selectedCalibration: SavedCalibration? {
        availableCalibrations.first { $0.cameraID == selectedCameraID && $0.displayID == selectedDisplayID }
    }
    var availableCalibrations: [SavedCalibration] {
        saved.filter { route in
            route.desktopSignature == desktop.signature && desktop.ids.contains(route.displayID) &&
                devices.contains(where: { $0.uniqueID == route.cameraID })
        }
    }
    func restoreCalibration() {
        let selected = availableCalibrations.first { $0.cameraID == selectedCameraID && $0.displayID == selectedDisplayID }
        calibrationLabel.stringValue = selected == nil
            ? "This camera/display pair needs calibration. Calibrated pairs: \(availableCalibrations.count)."
            : "This camera/display pair is calibrated. Total pairs: \(availableCalibrations.count). Recalibrate if you or a camera move."
    }

    @objc private func showWindow() { setup.show() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc func requestAccessibility() { control.requestPermission() }
    @objc func revealApp() { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
    @objc func showVoiceSetup() { voiceMenu.showSetup() }
    @objc func cameraChanged() {
        let wasRunning = running
        pause(); stopCameras(); previewConfirmed = false; restoreCalibration()
        if wasRunning { startCameras() }
    }
    @objc func displayChanged() { pause(); previewConfirmed = false; restoreCalibration(); updateGuide() }
    @objc func forgetPair() {
        let cameraID = selectedCameraID, displayID = selectedDisplayID
        pause(); stopCameras()
        saved.removeAll { $0.cameraID == cameraID && $0.displayID == displayID }
        saveCalibrations(); restoreCalibration()
        statusLabel.stringValue = "Camera/display calibration removed. Restart cameras to use the remaining pairs."
    }
    func saveCalibrations() { calibrationStore.save(saved) }
    private func refreshCameras() {
        let previous = selectedCameraID
        pause(); stopCameras()
        devices = Camera.devices
        cameraPicker.removeAllItems(); cameraPicker.addItems(withTitles: devices.map(\.localizedName))
        if let index = devices.firstIndex(where: { $0.uniqueID == previous }) { cameraPicker.selectItem(at: index) }
        if devices.isEmpty { cameraPicker.addItem(withTitle: "No camera found") }
        setup.startButton.isEnabled = !devices.isEmpty
        restoreCalibration()
        statusLabel.stringValue = "Camera connections changed. Select a camera and restart in preview mode."
    }
    private func stopCameras() {
        running = false
        if session.stage != .idle { cancelGuidedSetup() }
        cameraReady = false; poseSeen = nil; poseSeenAt = 0
        cameras.values.forEach { $0.stop() }; cameras.removeAll()
        engine.resetRouting(); setup.preview.frameData = nil; setup.startButton.title = "Start cameras"
    }
    func startCameras() {
        guard let selectedCameraID else { return }
        cameraProblem = ""; cameraReady = false; previewConfirmed = false
        running = true; startedAt = MonotonicClock.now()
        let ids = Set(availableCalibrations.map(\.cameraID) + [selectedCameraID])
        for id in ids {
            let source = Camera()
            source.setQuality(governor.quality)
            source.onFrame = { [weak self] frame in self?.receive(frame, cameraID: id) }
            source.onFace = { [weak self] face in
                DispatchQueue.main.async {
                    guard let self, self.running, id == self.selectedCameraID else { return }
                    self.viewingAngle.update(face)
                    self.session.receive(face: face, at: face?.time ?? MonotonicClock.now())
                }
            }
            source.onStatus = { [weak self] status in
                guard let self, self.running else { return }
                if id == self.selectedCameraID { self.statusLabel.stringValue = status }
            }
            source.onFailure = { [weak self] message in
                guard let self, self.running else { return }
                if id == self.selectedCameraID {
                    self.pause(); self.stopCameras(); self.cameraProblem = message
                    self.statusLabel.stringValue = message; self.updateGuide()
                }
            }
            cameras[id] = source; source.start(deviceID: id)
        }
        if let selected = cameras[selectedCameraID] { voice.presence = selected.facePresence }
        syncSessionCamera()
        voice.camera = { [weak self] in self?.running == true ? .running : .unavailable }
        setup.startButton.title = "Stop cameras"
    }
    @objc func toggleCamera() {
        if running {
            pause(); stopCameras(); statusLabel.stringValue = "Cameras stopped."
        } else {
            statusLabel.stringValue = "Requesting camera access…"; startCameras()
        }
    }

    // MARK: Live control

    /// Escape stops guided setup if one is running, and always pauses control.
    private func escapePressed() {
        if session.stage != .idle { cancelGuidedSetup() }
        pause()
    }

    @objc func pause() {
        liveEnabled = false
        setup.liveToggle.state = .off
        engine.resetTwoHandGestures()
        engine.resetInteraction()
        frames.removeAll()
        engine.resetRouting()
        if calibrating { cancelCalibration() }
        hud.gestureLabel.stringValue = "DISARMED · PREVIEW"
        statusLabel.stringValue = "Mac control paused. Hold a point to arm the preview again."
    }
    @objc func changeLive() {
        let wantsLive = setup.liveToggle.state == .on
        guard wantsLive else { pause(); updateGuide(); return }
        // Validate before changing the session. The checkbox used to turn on,
        // call pause(), then bounce off when permission was missing.
        let blocker: String?
        if !running || !cameraReady { blocker = "Start the camera first." }
        else if !previewConfirmed { blocker = "Check the cyan circle in preview and finish the setup guide first." }
        else if availableCalibrations.isEmpty, !session.isSpatialActive { blocker = "Calibrate aiming before enabling live control." }
        else if !control.isTrusted { blocker = "Window control is blocked for this copy. Replace the old Tony Stark entry in Accessibility settings, then return here." }
        else { blocker = nil }
        if let blocker {
            setup.liveToggle.state = liveEnabled ? .on : .off
            statusLabel.stringValue = blocker; updateGuide(); return
        }
        engine.resetInteraction()
        engine.resetTwoHandGestures()
        liveEnabled = true
        setup.liveToggle.state = .on
        statusLabel.stringValue = "Live control enabled. Hold a point to arm. Esc or the menu bar Pause stops control."
        updateGuide()
    }

    // MARK: Frames

    private func tick() {
        let trusted = control.isTrusted
        setup.permissionLabel.stringValue = trusted ? "Accessibility: allowed for this app" : "Window control blocked: macOS has not authorized this running copy."
        control.rememberFrontBrowser()
        setup.permissionLabel.textColor = trusted ? .systemGreen : .systemOrange
        if liveEnabled && !trusted { pause(); statusLabel.stringValue = "Accessibility access was removed. Control paused." }
        let now = MonotonicClock.now()
        tickCalibration(at: now)
        session.tick(now: now)
        if running && !calibrating { engine.expire(at: now) }
        updateCaptureQuality()
        updateGuide()
        debug.tick(at: now)
    }

    /// Runs on every screen refresh: places the ring and, when live, the pointer where the cursor track says it is now.
    private func refreshCursor(at now: Double) {
        guard let point = engine.cursor(at: now) else { return }
        // Voice deictics ("close this", "put that there") resolve against the target the hand is driving.
        // The mouse remains the fallback in VoiceController when no hand-driven cursor is active.
        voice.pointing.recordHand(point, at: now)
        guard point != lastRendered else { return }
        lastRendered = point
        if hud.overlay.isVisible, !aimCheckActive { hud.overlay.move(to: point) }
        if live { _ = control.perform(.moveCursor(point)) }
    }

    /// Steps the capture resolution and frame rate down when the Mac runs hot or in Low Power Mode, and back up when it recovers.
    private func updateCaptureQuality() {
        let before = governor.level
        let quality = governor.update(thermal: power.thermal, lowPowerMode: power.lowPowerMode, at: MonotonicClock.now())
        cameras.values.forEach { $0.setQuality(quality) }
        guard quality.level != before, running else { return }
        statusLabel.stringValue = quality.level == 0
            ? "Capture is back to full quality."
            : "The Mac is \(power.lowPowerMode ? "in Low Power Mode" : "running hot"), so capture is reduced to \(quality.resolution.width) × \(quality.resolution.height) at \(Int(quality.maxFPS)) fps."
    }

    private func receive(_ frame: CameraFrame, cameraID: String) {
        let tracked = frame.tracked
        guard running, tracked.time >= startedAt, MonotonicClock.now() - tracked.time < 0.25 else { return }
        debug.recorder?.append(tracked)
        if cameraID == selectedCameraID { setup.preview.frameData = frame; cameraReady = true }
        let observe: (HandObservation) -> Void = { [self] observation in
            let sample = observation.sample
            if cameraID == selectedCameraID {
                if calibrating { frames.append(CalibrationFrame(time: tracked.time, hand: sample)) }
                poseSeen = sample?.pose; poseSeenAt = tracked.time
                previewHandCount = observation.handCount
                partialHand = observation.isPartial
            }
            frames.removeAll { tracked.time - $0.time > 0.8 }
            if calibrating, cameraID == selectedCameraID {
                let pose = sample?.pose.rawValue.uppercased() ?? (partialHand ? "POSE UNCERTAIN" : "HAND NOT RESOLVED")
                hud.gestureLabel.stringValue = "CALIBRATING · \(observation.handCount == 2 ? "USE ONE HAND" : pose) · 3D · PREVIEW"
            }
        }
        if cameraID == selectedCameraID { session.receive(tracked, observed: observe) } else if session.stage == .idle { engine.process(tracked, observed: observe) }
    }
}
