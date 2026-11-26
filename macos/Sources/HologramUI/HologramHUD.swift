import AppKit
import Diagnostics
import Hologram
import Intent
import QuartzCore

/// The holographic HUD: one transparent window per display, drawn by Metal and SwiftUI, driven by the engine's `HologramEvent`s.
/// It draws nothing while idle: the windows are hidden and the frame timer is off until an event arrives, and both stop again when
/// the scene comes back empty. Call everything on the main thread (`handle` hops there by itself).
public final class HologramHUD {
    public var isEnabled = true {
        didSet { if !isEnabled { stop() } }
    }
    public var soundEnabled: Bool {
        get { sound.isEnabled }
        set { sound.isEnabled = newValue }
    }
    public var thumbnailsEnabled = false
    public let thumbnails: ScreenCaptureThumbnails

    private var state = HologramState()
    private let sound = HologramSound()
    private let metrics: SystemMetricsProvider
    private var sampler = SystemMetricsSampler()
    private var governor = EffectsGovernor()
    private var windows: [CGDirectDisplayID: HologramWindow] = [:]
    private var timer: Timer?
    private var screenObserver: NSObjectProtocol?
    private let device = MTLCreateSystemDefaultDevice()

    public init(metrics: SystemMetricsProvider = MacSystemMetrics()) {
        self.metrics = metrics
        thumbnails = ScreenCaptureThumbnails()
        thumbnails.onReady = { [weak self] id, data in self?.install(thumbnail: data, windowID: id) }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuildWindows()
        }
        refreshDisplays()
    }

    deinit { if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) } }

    /// Called by the presenter for every event the engine emits.
    public func handle(_ event: HologramEvent) {
        guard Thread.isMainThread else { DispatchQueue.main.async { [weak self] in self?.handle(event) }; return }
        let now = MonotonicClock.now()
        sound.play(event, at: now)
        guard isEnabled else { return }
        if case .windowLifted(let preview) = event, thumbnailsEnabled { _ = thumbnails.snapshot(of: preview) }
        state.handle(event, at: now)
        start()
    }

    /// Resizes everything by visual angle; call with each face result.
    public func updateViewing(distanceMM: Double?, millimetresPerPoint: Double) {
        state.updateViewing(distanceMM: distanceMM, millimetresPerPoint: millimetresPerPoint, at: MonotonicClock.now())
    }

    private func install(thumbnail data: Data, windowID: UInt32) {
        for window in windows.values { window.renderer?.setThumbnail(data, windowID: windowID) }
    }

    private func refreshDisplays() {
        var bounds: [DisplayID: CGRect] = [:]
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            bounds[id] = CGDisplayBounds(id)
        }
        state.displays = bounds
        state.mainDisplay = CGMainDisplayID()
        sound.displays = bounds
        sound.desktop = bounds.values.reduce(CGRect.null) { $0.union($1) }
    }

    private func rebuildWindows() {
        stop()
        windows.values.forEach { $0.orderOut(nil) }
        windows.removeAll()
        refreshDisplays()
    }

    private func makeWindows() {
        guard windows.isEmpty else { return }
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            windows[id] = HologramWindow(screen: screen, displayID: id, renderer: HologramRenderer(device: device))
        }
    }

    private func start() {
        guard timer == nil else { return }
        makeWindows()
        state.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        state.reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.frame() }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        windows.values.forEach { $0.orderOut(nil) }
        sampler.reset()
        state.panels = []
    }

    private func frame() {
        let started = CACurrentMediaTime()
        let now = MonotonicClock.now()
        if state.wantsMetrics, sampler.sample(metrics, at: now) { state.panels = SystemPanels.models(for: sampler) }
        let scene = state.scene(at: now)
        guard !scene.isEmpty else { stop(); return }
        let reduceMotion = state.reduceMotion
        var gpu = 0.0
        for window in windows.values {
            guard let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == window.displayID }) else { continue }
            let origin = CGDisplayBounds(window.displayID).origin
            if window.frame != screen.frame { window.fit(to: screen) }
            if !window.isVisible { window.orderFrontRegardless() }
            if let renderer = window.renderer {
                renderer.scene = scene; renderer.origin = origin; renderer.reduceMotion = reduceMotion
                renderer.view.draw()
                gpu = max(gpu, renderer.lastGPUMilliseconds)
            }
            window.overlay.texts = scene.texts.map { var t = $0; t.position = CGPoint(x: t.position.x - origin.x, y: t.position.y - origin.y); return t }
            window.overlay.symbols = scene.symbols.map { var y = $0; y.center = CGPoint(x: y.center.x - origin.x, y: y.center.y - origin.y); return y }
        }
        state.effects = governor.record(frameMilliseconds: (CACurrentMediaTime() - started) * 1000 + gpu)
    }
}

/// Sends the engine's presenter calls to the existing HUD and the hologram events to both.
public final class HologramPresenter: IntentPresenter {
    private let base: IntentPresenter
    private let hud: HologramHUD

    public init(wrapping base: IntentPresenter, hud: HologramHUD) { self.base = base; self.hud = hud }

    public func setGesture(_ text: String) { base.setGesture(text) }
    public func setStatus(_ text: String) { base.setStatus(text) }
    public func setCloseTabStatus(_ text: String) { base.setCloseTabStatus(text) }
    public func hideCloseTabStatus() { base.hideCloseTabStatus() }
    public func showTarget(at point: CGPoint, message: String, live: Bool) { base.showTarget(at: point, message: message, live: live) }
    public func hideTarget() { base.hideTarget() }
    public func hologram(_ event: HologramEvent) { base.hologram(event); hud.handle(event) }
}
