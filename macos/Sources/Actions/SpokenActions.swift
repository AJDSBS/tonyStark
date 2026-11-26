import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Intent

/// Carries out `SpokenCommand`s: keyboard shortcuts, media keys, Accessibility window
/// actions and NSWorkspace app control. Voice decides whether a command may run
/// (owner, presence, confirmation); this only does it.
extension DesktopControl {
    func perform(_ command: SpokenCommand) -> CommandOutcome {
        switch command {
        case .openApp(let name):
            return openApplication(named: name)
        case .switchToApp(let name):
            if let app = runningApplication(named: name) {
                return app.activate() ? .done : .failed("Could not switch to \(name).")
            }
            return openApplication(named: name)
        case .showDesktop:
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = ["1"]
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                              configuration: configuration) { _, _ in }
            return .done
        default:
            break
        }
        guard isTrusted else { return .failed("Accessibility access is required for voice commands that control apps.") }
        switch command {
        case .closeWindow(let point):
            guard let window = point.map(axWindow(at:)) ?? frontWindow() else { return .failed("There is no window there to close.") }
            guard let button = axAttribute(window, kAXCloseButtonAttribute as CFString), CFGetTypeID(button) == AXUIElementGetTypeID(),
                  AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success else {
                return .failed("This window has no close button that Accessibility can press.")
            }
        case .minimizeWindow(let point):
            guard let window = point.map(axWindow(at:)) ?? frontWindow(),
                  AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
                return .failed("This window couldn’t be minimized.")
            }
        case .closeTab: key(kVK_ANSI_W, .maskCommand)
        case .newTab: key(kVK_ANSI_T, .maskCommand)
        case .newWindow: key(kVK_ANSI_N, .maskCommand)
        case .toggleFullScreen: key(kVK_ANSI_F, [.maskCommand, .maskControl])
        case .undo: key(kVK_ANSI_Z, .maskCommand)
        case .redo: key(kVK_ANSI_Z, [.maskCommand, .maskShift])
        case .copy: key(kVK_ANSI_C, .maskCommand)
        case .paste: key(kVK_ANSI_V, .maskCommand)
        case .selectAll: key(kVK_ANSI_A, .maskCommand)
        case .save: key(kVK_ANSI_S, .maskCommand)
        case .delete:
            let finder = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
            key(kVK_Delete, finder ? .maskCommand : [])
        case .send:
            let mail = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.mail"
            if mail { key(kVK_ANSI_D, [.maskCommand, .maskShift]) } else { key(kVK_Return, []) }
        case .hideApp:
            guard let app = frontOtherApplication() else { return .failed("No other app is in front.") }
            app.hide()
        case .quitApp(let name):
            guard let app = name.map(runningApplication(named:)) ?? frontOtherApplication() else {
                return .failed(name.map { "\($0) isn’t running." } ?? "No other app is in front.")
            }
            guard app.bundleIdentifier != Bundle.main.bundleIdentifier, app.terminate() else {
                return .failed("Could not quit \(app.localizedName ?? "that app").")
            }
        case .playPause: mediaKey(16)
        case .nextTrack: mediaKey(19)
        case .previousTrack: mediaKey(20)
        case .volumeUp(let steps): for _ in 0..<max(1, min(steps, 16)) { mediaKey(0) }
        case .volumeDown(let steps): for _ in 0..<max(1, min(steps, 16)) { mediaKey(1) }
        case .mute: mediaKey(7)
        case .moveWindow(let from, let to):
            if let error = grab(at: from) { return .failed(error) }
            defer { release() }
            if let error = drag(to: to) { return .failed(error) }
        case .openApp, .switchToApp, .showDesktop:
            break
        }
        return .done
    }

    private func key(_ code: Int, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    /// Posts a hardware media key (NX_KEYTYPE_*: 0 volume up, 1 down, 7 mute, 16 play, 19 next, 20 previous).
    private func mediaKey(_ type: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data = (type << 16) | ((down ? 0xA : 0xB) << 8)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                               context: nil, subtype: 8, data1: data, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private func frontOtherApplication() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    private func frontWindow() -> AXUIElement? {
        guard let app = frontOtherApplication(),
              let window = axAttribute(AXUIElementCreateApplication(app.processIdentifier), kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return (window as! AXUIElement)
    }

    private func runningApplication(named name: String) -> NSRunningApplication? {
        let wanted = name.lowercased()
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.localizedName?.lowercased() == wanted
        }
    }

    private func openApplication(named name: String) -> CommandOutcome {
        let wanted = name.lowercased() + ".app"
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        for folder in folders {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder),
                  let match = entries.first(where: { $0.lowercased() == wanted }) else { continue }
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: folder).appendingPathComponent(match),
                                              configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            return .done
        }
        return .failed("I couldn’t find an app called \(name).")
    }

    private func axAttribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name, &value) == .success ? value : nil
    }

    private func axWindow(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        if let value = axAttribute(element, kAXWindowAttribute as CFString), CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        for _ in 0..<12 {
            if (axAttribute(element, kAXRoleAttribute as CFString) as? String) == kAXWindowRole { return element }
            guard let parent = axAttribute(element, kAXParentAttribute as CFString), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return nil
    }
}
