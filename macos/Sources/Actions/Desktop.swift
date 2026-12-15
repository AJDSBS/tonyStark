import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Gestures
import Intent
import Perception

/// The connected displays in global desktop points (Quartz, origin top-left).
public struct Desktop: DisplayLayout {
    public let ids: [CGDirectDisplayID]
    let displays: [CGRect]
    let bounds: CGRect
    /// Changes whenever a display is added, removed, moved or resized.
    public let signature: String

    public init() {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var activeIDs = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &activeIDs, &count)
        ids = Array(activeIDs.prefix(Int(count)))
        displays = ids.map { CGDisplayBounds($0) }
        bounds = displays.reduce(CGRect.null) { $0.union($1) }
        signature = ids.map { id in
            let r = CGDisplayBounds(id)
            return "\(id):\(r.origin.x),\(r.origin.y),\(r.width),\(r.height)"
        }.sorted().joined(separator: ";")
    }

    public func displayName(_ id: CGDirectDisplayID) -> String {
        let screen = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
        return screen?.localizedName ?? "Display \(id)"
    }
    public func bounds(of id: CGDirectDisplayID) -> CGRect? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        return displays[index]
    }
    public func calibrationTargets(for id: CGDirectDisplayID) -> [CGPoint] {
        guard let r = bounds(of: id) else { return [] }
        return [Point(0.12, 0.12), Point(0.88, 0.12), Point(0.88, 0.88), Point(0.12, 0.88)].map {
            CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height)
        }
    }
}

final class DesktopControl {
    struct BrowserTabTarget: Equatable {
        enum Window {
            case chrome(CGWindowID)
            case accessibility(AXUIElement)
        }

        let browser: NSRunningApplication
        let window: Window
        var name: String { browser.localizedName ?? "the browser" }

        static func == (lhs: Self, rhs: Self) -> Bool {
            guard lhs.browser.processIdentifier == rhs.browser.processIdentifier else { return false }
            switch (lhs.window, rhs.window) {
            case (.chrome(let a), .chrome(let b)): return a == b
            case (.accessibility(let a), .accessibility(let b)): return CFEqual(a, b)
            default: return false
            }
        }
    }

    private static let chromeBundleID = "com.google.Chrome"
    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", chromeBundleID, "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium"
    ]
    private var window: AXUIElement?
    private var selectedWindow: AXUIElement?
    private var windowOrigin: CGPoint = .zero
    private var grabOrigin: CGPoint = .zero
    private var recentBrowserTarget: BrowserTabTarget?
    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    func moveCursor(_ point: CGPoint) {
        guard isTrusted else { return }
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    func scroll(_ pixels: Int32, at point: CGPoint) {
        guard isTrusted, let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                             wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0) else { return }
        event.location = point
        event.post(tap: .cghidEventTap)
    }
    func click(at point: CGPoint, selectWindow: Bool = false) -> Bool {
        clearSelection()
        guard isTrusted, !CGEventSource.buttonState(.hidSystemState, button: .left),
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else { return false }
        if selectWindow { selectedWindow = windowAt(point) }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
    func clearSelection() { selectedWindow = nil }

    func minimizeSelection() -> String? {
        let target = selectedWindow
        clearSelection()
        guard isTrusted else { return "Accessibility access is required to minimize a window." }
        guard let target else { return "Point inside an app window and open your palm to select it first." }

        var pid: pid_t = 0
        guard AXUIElementGetPid(target, &pid) == .success,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = focusedWindow(of: pid),
              CFEqual(focused, target) else {
            return "The selected window lost focus. Point at it and open your palm to select it again."
        }
        let result = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        return result == .success ? nil : "This window couldn’t be minimized. Try a regular Finder or browser window."
    }
    func missionControl() {
        guard isTrusted else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                          configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
    func rememberFrontBrowser() {
        guard isTrusted, let front = NSWorkspace.shared.frontmostApplication,
              let id = front.bundleIdentifier, Self.browserBundleIDs.contains(id) else { return }
        recentBrowserTarget = target(for: front)
    }

    private func target(for browser: NSRunningApplication) -> BrowserTabTarget? {
        // Prefer the actual focused Accessibility window. An on-screen window list
        // can contain Chrome's profile picker and omit windows on other Spaces.
        if let window = focusedWindow(of: browser.processIdentifier) {
            return BrowserTabTarget(browser: browser, window: .accessibility(window))
        }
        if browser.bundleIdentifier == Self.chromeBundleID,
           let window = visibleChromeWindows(for: browser).first {
            return BrowserTabTarget(browser: browser, window: .chrome(window))
        }
        return nil
    }

    func browserTabTarget() -> BrowserTabTarget? {
        guard isTrusted, let front = NSWorkspace.shared.frontmostApplication else { return nil }
        if let id = front.bundleIdentifier, Self.browserBundleIDs.contains(id) {
            let target = target(for: front)
            recentBrowserTarget = target
            return target
        }
        if front.processIdentifier == NSRunningApplication.current.processIdentifier {
            if let recent = recentBrowserTarget, !recent.browser.isTerminated,
               !recent.browser.isHidden, targetWindowExists(recent) { return recent }
            let chromeApps = NSRunningApplication.runningApplications(withBundleIdentifier: Self.chromeBundleID)
                .filter { !$0.isHidden && !$0.isTerminated }
            guard let chrome = chromeApps.first, chromeApps.count == 1 else { return nil }
            let windows = visibleChromeWindows(for: chrome)
            guard let window = windows.first, windows.count == 1 else { return nil }
            return target(for: chrome) ?? BrowserTabTarget(browser: chrome, window: .chrome(window))
        }
        return nil
    }

    private func targetWindowExists(_ target: BrowserTabTarget) -> Bool {
        switch target.window {
        case .chrome(let id): return visibleChromeWindows(for: target.browser).contains(id)
        case .accessibility(let window):
            let app = AXUIElementCreateApplication(target.browser.processIdentifier)
            let windows = attribute(app, kAXWindowsAttribute as CFString) as? [AXUIElement] ?? []
            return windows.contains { CFEqual($0, window) } &&
                (attribute(window, kAXMinimizedAttribute as CFString) as? Bool) != true
        }
    }

    private func visibleChromeWindows(for chrome: NSRunningApplication) -> [CGWindowID] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
        return windows.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == chrome.processIdentifier,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == normalLayer,
                  let alpha = window[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0 else { return nil }
            return (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
    }

    @MainActor
    func closeBrowser(_ target: BrowserTabTarget, action: BrowserCloseAction) async -> String? {
        guard isTrusted else { return "Accessibility access is required to close a browser tab or window." }
        let pid = target.browser.processIdentifier
        let currentPID = NSRunningApplication.current.processIdentifier
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == currentPID {
            guard targetWindowExists(target),
                  target.browser.activate(from: .current, options: []) else {
                return "Select the browser window you want to close, then repeat the gesture."
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.6
            while NSWorkspace.shared.frontmostApplication?.processIdentifier == currentPID,
                  ProcessInfo.processInfo.systemUptime < deadline {
                do { try await Task.sleep(for: .milliseconds(30)) }
                catch { return "Tab close canceled." }
            }
        }

        guard !Task.isCancelled, isTrusted,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return "\(target.name) isn’t in front. Click its tab and try again."
        }
        let sameWindow: Bool
        switch target.window {
        case .chrome(let id):
            sameWindow = visibleChromeWindows(for: target.browser).first == id
        case .accessibility(let window):
            sameWindow = focusedWindow(of: pid).map { CFEqual($0, window) } ?? false
        }
        guard sameWindow else {
            return "The browser window changed. Select a tab and repeat the gesture."
        }
        let key = CGKeyCode(kVK_ANSI_W)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            return "Couldn’t send the close-tab command."
        }
        let flags: CGEventFlags = action == .window ? [.maskCommand, .maskShift] : .maskCommand
        down.flags = flags
        up.flags = flags
        // Browser shortcuts go through the normal keyboard event stream, after
        // verifying the intended browser and exact window are still in front.
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return nil
    }
    private func focusedWindow(of pid: pid_t) -> AXUIElement? {
        guard let window = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }
    private func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name, &value) == .success ? value : nil
    }
    private func windowAt(_ point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        if let value = attribute(element, kAXWindowAttribute as CFString), CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        for _ in 0..<12 {
            if (attribute(element, kAXRoleAttribute as CFString) as? String) == kAXWindowRole { return element }
            guard let parent = attribute(element, kAXParentAttribute as CFString), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return nil
    }
    func grab(at point: CGPoint) -> String? {
        release()
        guard isTrusted else { return "Accessibility access is required for live control." }
        guard let target = windowAt(point) else { return "No movable window at the target. Aim inside an ordinary app window." }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target, kAXPositionAttribute as CFString, &settable) == .success, settable.boolValue,
              let value = attribute(target, kAXPositionAttribute as CFString), CFGetTypeID(value) == AXValueGetTypeID() else {
            return "This window cannot be moved through Accessibility. Full-screen windows and Mission Control thumbnails aren't supported."
        }
        var origin: CGPoint = .zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &origin) else { return "Could not read this window's position." }
        window = target; windowOrigin = origin; grabOrigin = point
        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        return nil
    }
    func drag(to point: CGPoint) -> String? {
        guard isTrusted, let window else { return nil }
        var origin = CGPoint(x: windowOrigin.x + point.x - grabOrigin.x, y: windowOrigin.y + point.y - grabOrigin.y)
        guard let value = AXValueCreate(.cgPoint, &origin),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success else {
            release()
            return "The app refused the window move. Release the pinch and try a different window."
        }
        return nil
    }
    func release() { window = nil }

    private static let zoomStep = log(1.1)
    /// Exact reciprocal steps can land a few ulps below the threshold although they are meant to be one step.
    private static let stepTolerance = 1e-9
    private static let rotateStep = 0.5
    private var pendingZoom = 0.0
    private var pendingRotation = 0.0

    private func press(_ key: Int, flags: CGEventFlags) -> Bool {
        guard isTrusted,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// Zoom arrives as small multiplicative deltas; each time they add up to a 10% step the app gets Command-plus or Command-minus.
    func zoom(by factor: Double) -> String? {
        guard isTrusted else { return "Accessibility access is required to zoom." }
        guard factor > 0 else { return nil }
        pendingZoom += log(factor)
        while abs(pendingZoom) >= Self.zoomStep - Self.stepTolerance {
            let growing = pendingZoom > 0
            pendingZoom -= growing ? Self.zoomStep : -Self.zoomStep
            guard press(growing ? kVK_ANSI_Equal : kVK_ANSI_Minus, flags: .maskCommand) else { return "Couldn’t send the zoom command." }
        }
        return nil
    }

    /// Best effort: apps that rotate on Command-R and Command-L (Preview, Photos) turn a step of about 30 degrees at a time.
    func rotate(by radians: Double) -> String? {
        guard isTrusted else { return "Accessibility access is required to rotate." }
        pendingRotation += radians
        while abs(pendingRotation) >= Self.rotateStep {
            let counterClockwise = pendingRotation > 0
            pendingRotation -= counterClockwise ? Self.rotateStep : -Self.rotateStep
            guard press(counterClockwise ? kVK_ANSI_L : kVK_ANSI_R, flags: .maskCommand) else { return "Couldn’t send the rotate command." }
        }
        return nil
    }

    func dismiss() -> String? {
        press(kVK_Escape, flags: []) ? nil : "Accessibility access is required to dismiss."
    }

    func switchSpace(_ direction: SpaceDirection) -> String? {
        let key = direction == .left ? kVK_LeftArrow : kVK_RightArrow
        return press(key, flags: [.maskControl, .maskSecondaryFn]) ? nil : "Accessibility access is required to switch Spaces."
    }

    private func frame(of window: AXUIElement) -> CGRect? {
        guard let position = attribute(window, kAXPositionAttribute as CFString), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(window, kAXSizeAttribute as CFString), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// Sends the grabbed window, or else the selected one, to the same relative spot on another display, shrunk if it would not fit.
    func moveWindow(toDisplay id: DisplayID) -> String? {
        guard isTrusted else { return "Accessibility access is required to move a window to another display." }
        guard let target = window ?? selectedWindow, let current = frame(of: target) else { return "There is no window to send to another display." }
        let desktop = Desktop()
        guard let destination = desktop.bounds(of: id) else { return "That display is no longer connected." }
        let middle = CGPoint(x: current.midX, y: current.midY)
        let source = desktop.displays.first { $0.contains(middle) } ?? destination
        var size = CGSize(width: min(current.width, destination.width), height: min(current.height, destination.height))
        var origin = CGPoint(
            x: destination.minX + (current.minX - source.minX) * destination.width / max(source.width, 1),
            y: destination.minY + (current.minY - source.minY) * destination.height / max(source.height, 1))
        origin.x = min(max(origin.x, destination.minX), destination.maxX - size.width)
        origin.y = min(max(origin.y, destination.minY), destination.maxY - size.height)
        if size != current.size, let value = AXValueCreate(.cgSize, &size) {
            _ = AXUIElementSetAttributeValue(target, kAXSizeAttribute as CFString, value)
        }
        guard let value = AXValueCreate(.cgPoint, &origin),
              AXUIElementSetAttributeValue(target, kAXPositionAttribute as CFString, value) == .success else {
            return "The app refused the window move."
        }
        windowOrigin = origin
        _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        return nil
    }

    /// Presses the grabbed (or else selected) window's own close button, so the app can still ask about unsaved work.
    func closeGrabbedWindow() -> String? {
        guard isTrusted else { return "Accessibility access is required to close a window." }
        let target = window ?? selectedWindow
        window = nil
        clearSelection()
        guard let target else { return "There is no window to close." }
        guard let button = attribute(target, kAXCloseButtonAttribute as CFString), CFGetTypeID(button) == AXUIElementGetTypeID(),
              AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success else {
            return "This window has no close button the system can press."
        }
        return nil
    }

    func windowPreview(at point: CGPoint) -> WindowPreview? {
        guard isTrusted, let target = windowAt(point), let frame = frame(of: target) else { return nil }
        var pid: pid_t = 0
        _ = AXUIElementGetPid(target, &pid)
        let listing = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let number = listing.first { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let dictionary = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return false }
            return abs(bounds.minX - frame.minX) < 2 && abs(bounds.minY - frame.minY) < 2
                && abs(bounds.width - frame.width) < 2 && abs(bounds.height - frame.height) < 2
        }.flatMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        let desktop = Desktop()
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        let display = zip(desktop.ids, desktop.displays).first { $0.1.contains(middle) }?.0 ?? desktop.ids.first ?? 0
        return WindowPreview(
            windowID: number,
            title: attribute(target, kAXTitleAttribute as CFString) as? String ?? "",
            appName: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "",
            frame: frame,
            displayID: display)
    }
}
