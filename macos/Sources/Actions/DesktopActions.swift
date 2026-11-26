import AppKit
import Foundation
import Gestures
import Intent

/// Carries out commands on the real desktop through Accessibility and event injection.
/// It also owns the asynchronous browser close and the tab-then-window repeat rule.
public final class DesktopActions: CommandExecutor {
    private let control = DesktopControl()
    private var closeSequence = BrowserCloseSequence<DesktopControl.BrowserTabTarget>()
    private var preparedTarget: DesktopControl.BrowserTabTarget?
    private var closeTask: Task<Void, Never>?
    private let isLive: () -> Bool
    public var browserCloseReport: ((String) -> Void)?

    /// `isLive` is checked again just before an asynchronous close fires.
    public init(isLive: @escaping () -> Bool) { self.isLive = isLive }

    public var isTrusted: Bool { control.isTrusted }
    public func requestPermission() { control.requestPermission() }
    /// Tracks the most recently used browser window so a close gesture still has a
    /// target while Tony Stark itself is in front.
    public func rememberFrontBrowser() { control.rememberFrontBrowser() }
    public func release() { control.release() }

    public func perform(_ command: Command) -> CommandOutcome {
        switch command {
        case .moveCursor(let point):
            control.moveCursor(point)
        case .scroll(let pixels, let point):
            control.scroll(pixels, at: point)
        case .click(let point, let selectWindow):
            guard control.click(at: point, selectWindow: selectWindow) else {
                return .failed("Could not click. Check Accessibility access and release the mouse button if held.")
            }
        case .minimizeSelectedWindow:
            if let reason = control.minimizeSelection() { return .failed(reason) }
        case .missionControl:
            control.missionControl()
        case .grabWindow(let point):
            if let error = control.grab(at: point) { return .failed(error) }
        case .dragWindow(let point):
            if let error = control.drag(to: point) { return .failed(error) }
        case .releaseWindow:
            control.release()
        case .clearSelection:
            control.clearSelection()
        case .closeBrowserTab:
            return startBrowserClose()
        case .zoom(let factor, _):
            if let reason = control.zoom(by: factor) { return .failed(reason) }
        case .rotate(let radians, _):
            if let reason = control.rotate(by: radians) { return .failed(reason) }
        case .moveWindowToDisplay(let display):
            if let reason = control.moveWindow(toDisplay: display) { return .failed(reason) }
        case .closeGrabbedWindow:
            if let reason = control.closeGrabbedWindow() { return .failed(reason) }
        case .dismiss:
            if let reason = control.dismiss() { return .failed(reason) }
        case .switchSpace(let direction):
            if let reason = control.switchSpace(direction) { return .failed(reason) }
        case .plugin:
            return .failed("Not available yet.")
        case .spoken(let spoken):
            return control.perform(spoken)
        }
        return .done
    }

    public func windowPreview(at point: CGPoint) -> WindowPreview? { control.windowPreview(at: point) }

    public func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate? {
        preparedTarget = control.browserTabTarget()
        guard let target = preparedTarget else { return nil }
        return BrowserCloseCandidate(name: target.name, closesWindow: closeSequence.action(for: target, at: time) == .window)
    }

    public func forgetPreparedBrowserClose() { preparedTarget = nil }

    public func cancelBrowserClose() {
        preparedTarget = nil
        closeTask?.cancel()
        closeTask = nil
        closeSequence.reset()
    }

    private func startBrowserClose() -> CommandOutcome {
        guard closeTask == nil else { return .ignored }
        guard let target = preparedTarget ?? control.browserTabTarget() else {
            closeSequence.reset()
            return .failed("Gesture recognized. Click the Chrome tab you want to close and try again.")
        }
        closeTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { closeTask = nil } }
            guard isLive() else { return }
            let action = closeSequence.action(for: target, at: ProcessInfo.processInfo.systemUptime)
            let failure = await control.closeBrowser(target, action: action)
            guard !Task.isCancelled else { return }
            if let failure {
                closeSequence.reset()
                browserCloseReport?(failure)
            } else {
                closeSequence.recordSuccess(action, target: target, at: ProcessInfo.processInfo.systemUptime)
                browserCloseReport?(action == .window
                    ? "Sent close-window command to \(target.name)."
                    : "Sent close-tab command to \(target.name). Repeat palms → fists within 3 seconds to close this window.")
            }
        }
        return .done
    }
}
