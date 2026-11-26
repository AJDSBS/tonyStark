import Foundation
import Gestures
import Perception

/// The Stark gestures as the engine runs them: each recognizer is a pure state machine in Gestures; this decides what
/// the rest of the pipeline does while one is in progress, performs the command (only when live), and reports every
/// step to the presenter as a `HologramEvent`.
extension IntentEngine {
    private var mode: String { live ? "LIVE" : "PREVIEW" }

    private func emit(_ event: HologramEvent) { presenter.hologram(event) }

    /// Where a point in aspect-corrected camera units lands on the display of the active route, or the first display.
    private func screenPoint(forCamera point: Point, aspect: Double) -> CGPoint {
        let route = activeRoute ?? context.routes.first
        guard let route, let bounds = layout.bounds(of: route.displayID) ?? layout.ids.first.flatMap({ layout.bounds(of: $0) }),
              let mapped = route.mapping.map(Point(point.x / aspect, point.y)) else {
            return layout.ids.first.flatMap { layout.bounds(of: $0) }.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
        }
        return layout.clamp(CGPoint(x: bounds.minX + min(1, max(0, mapped.x)) * (bounds.width - 1),
                                    y: bounds.minY + min(1, max(0, mapped.y)) * (bounds.height - 1)))
    }

    // MARK: Two hands

    /// Runs the zoom and rotate recognizer; true while the two pinching hands belong to it.
    func starkTransform(_ hands: [ClapHand], aspect: Double, at now: Double) -> Bool {
        let event = stark.transform.update(hands, at: now)
        switch event {
        case .changed(let step)?:
            if step.zoom != 1, !stark.announcedZoom { stark.announcedZoom = true; emit(.recognized("zoom")) }
            if step.rotation != 0, !stark.announcedRotation { stark.announcedRotation = true; emit(.recognized("rotate")) }
            let center = screenPoint(forCamera: step.center, aspect: aspect)
            if live {
                if step.zoom != 1 { _ = executor.perform(.zoom(step.zoom, at: center)) }
                if step.rotation != 0 { _ = executor.perform(.rotate(step.rotation, at: center)) }
            }
            emit(.transform(zoom: step.totalZoom, rotation: step.totalRotation, center: center))
            stampAction()
            presenter.setGesture("\(stark.transform.isZooming && stark.transform.isRotating ? "ZOOM + ROTATE" : stark.transform.isRotating ? "ROTATE" : "ZOOM") · \(mode)")
        case .ended?:
            stark.announcedZoom = false; stark.announcedRotation = false
            emit(.transformEnded)
            presenter.setGesture("TRANSFORM ENDED · \(mode)")
        case nil:
            if stark.transform.isEngaged { presenter.setGesture("TWO HANDS PINCHING · \(mode)") }
        }
        return stark.transform.isEngaged || event == .ended
    }

    // MARK: One hand

    /// Feeds the single-hand Stark recognizers. True when the frame is consumed because the radial menu owns the hand.
    func starkSingleHand(_ hand: ClapHand?, cameraID: String, at now: Double) -> Bool {
        guard cameraID == (activeRoute?.cameraID ?? context.selectedCameraID ?? context.routes.first?.cameraID) else { return false }
        let wasOpen = stark.radial.isOpen
        if !wasOpen { stark.items = context.radialMenuItems }
        let events = stark.radial.update(hand, aiming: machine.armed && hand?.pose == .point, itemCount: stark.items.count, at: now)
        handleRadial(events)
        if wasOpen || stark.radial.isOpen { return true }
        if stark.push.update(hand, at: now) {
            emit(.recognized("push"))
            if live { _ = executor.perform(.dismiss) }
            emit(.dismissed)
            stampAction()
            presenter.setGesture("PUSH · DISMISS · \(mode)")
            presenter.setStatus(live ? "Dismissed." : "PREVIEW: recognized your dismiss push.")
        }
        if let direction = stark.swipe.update(hand, at: now) {
            let space: SpaceDirection = direction == .left ? .left : .right
            emit(.recognized(direction == .left ? "swipeLeft" : "swipeRight"))
            if live { _ = executor.perform(.switchSpace(space)) }
            emit(.spaceSwiped(space))
            stampAction()
            presenter.setGesture("SWIPE \(direction == .left ? "LEFT" : "RIGHT") · SPACE · \(mode)")
            presenter.setStatus(live ? "Switched Space." : "PREVIEW: recognized your Space swipe.")
        }
        return false
    }

    func starkExpire(at now: Double) {
        guard starkEnabled else { return }
        handleRadial(stark.radial.expire(at: now))
    }

    // MARK: Radial menu

    private func handleRadial(_ events: [RadialEvent]) {
        for event in events {
            switch event {
            case .opened:
                let center = lastPoint ?? activeRoute.flatMap { layout.bounds(of: $0.displayID) }.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
                stark.radialCenter = center
                emit(.recognized("radialMenu"))
                emit(.radialOpened(center: center, items: stark.items))
                presenter.setGesture("RADIAL MENU · \(mode)")
                presenter.setStatus("Move your hand toward a command and close your fist to choose it. Push your palm to close the menu.")
            case .highlighted(let index):
                emit(.radialHighlighted(index))
            case .confirmed(let index):
                emit(.radialConfirmed(index))
                runMenuItem(stark.items[index])
            case .closed:
                closeRadial(pushed: false, emitClosed: true)
            }
        }
    }

    /// Shuts the menu and returns the pipeline to a clean slate, as after any two-hand gesture.
    func closeRadial(pushed: Bool, emitClosed: Bool = true) {
        stark.radial.reset()
        if emitClosed { emit(.radialClosed) }
        if pushed { emit(.dismissed) }
        resetInteraction(); selector.reset(); observations.removeAll()
        presenter.setGesture("RADIAL MENU CLOSED · \(mode)")
    }

    private func runMenuItem(_ item: RadialMenuItem) {
        if item.action == .builtin("help") {
            emit(.helpShown(context.helpLines))
            presenter.setStatus("Gesture and voice help is on screen. Push your palm to close it.")
            return
        }
        let command: Command?
        switch item.action {
        case .plugin(let id): command = .plugin(id: id, argument: nil)
        case .builtin(let name):
            switch name {
            case "missionControl": command = .missionControl
            case "minimize": command = .minimizeSelectedWindow
            case "closeBrowserTab": command = .closeBrowserTab
            case "dismiss": command = .dismiss
            case "switchSpace.left": command = .switchSpace(.left)
            case "switchSpace.right": command = .switchSpace(.right)
            case "click": command = stark.radialCenter == .zero ? nil : .click(at: stark.radialCenter, selectWindow: false)
            default: command = nil
            }
        }
        guard let command else {
            presenter.setStatus("\(item.title) is not available from the menu.")
            return
        }
        stampAction()
        guard live else {
            presenter.setStatus("PREVIEW: chose \(item.title).")
            return
        }
        if case .failed(let message) = executor.perform(command) { presenter.setStatus(message) }
        else { presenter.setStatus("\(item.title).") }
    }

    // MARK: Grabbed window

    func starkWindowLifted(at target: CGPoint, now: Double) {
        stark.release.reset()
        stark.release.add(Point(Double(target.x), Double(target.y)), at: now)
        let display = layout.display(containing: target) ?? activeRoute?.displayID ?? layout.ids.first ?? 0
        emit(.windowLifted(executor.windowPreview(at: target) ?? WindowPreview(
            title: "Window", appName: "", frame: CGRect(x: target.x - 320, y: target.y - 200, width: 640, height: 400), displayID: display)))
    }

    /// `hand` is where the hand puts the window before it is kept on a screen: a toss near the top edge still has its full stroke.
    func starkWindowMoved(to target: CGPoint, hand: CGPoint, now: Double) {
        stark.release.add(Point(Double(hand.x), Double(hand.y)), at: now)
        emit(.windowMoved(to: target))
    }

    /// Decides what letting go of the window means: a fast stroke to the side sends it to the next screen if there is
    /// one, a fast stroke up tosses it away, anything else (including losing the hand) is an ordinary drop.
    func starkWindowReleased(handVisible: Bool) {
        defer { stark.release.reset() }
        let bounds = activeRoute.flatMap { layout.bounds(of: $0.displayID) }
        guard starkEnabled, handVisible, let stroke = stark.release.stroke(displayWidth: Double(bounds?.width ?? 0), displayHeight: Double(bounds?.height ?? 0)) else {
            emit(.windowDropped)
            return
        }
        switch stroke.direction {
        case .up:
            emit(.recognized("toss"))
            if live { _ = executor.perform(.closeGrabbedWindow) }
            emit(.windowTossed(velocity: CGPoint(x: stroke.velocity.x, y: stroke.velocity.y)))
            presenter.setStatus(live ? "Tossed the window away." : "PREVIEW: recognized your toss.")
        case .left, .right:
            let start = CGPoint(x: stroke.start.x, y: stroke.start.y)
            guard let from = layout.display(containing: start) ?? activeRoute?.displayID,
                  let target = layout.neighbor(of: from, toward: stroke.direction == .left ? .left : .right) else {
                emit(.windowDropped)
                return
            }
            emit(.recognized("flick"))
            if live { _ = executor.perform(.moveWindowToDisplay(target)) }
            emit(.windowSent(to: target))
            presenter.setStatus(live ? "Sent the window to \(layout.displayName(target))." : "PREVIEW: recognized your flick to \(layout.displayName(target)).")
        }
        stampAction()
    }
}
