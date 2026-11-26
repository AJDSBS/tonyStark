import AppKit
import Gestures

/// The accessibility options as a menu. Each choice changes the interaction profile, hands it to the engine at once,
/// and saves it, so it is still in force the next time the app starts.
extension AppDelegate {
    func makeAccessibilityMenu() -> NSMenu {
        let menu = NSMenu(title: "Accessibility")
        menu.delegate = self
        let stabilization = NSMenuItem(title: "Steady the cursor", action: nil, keyEquivalent: "")
        let steady = NSMenu()
        for (title, value) in [("Off", AccessibilityOptions.Stabilization.off), ("Automatic (notice a tremor)", .auto), ("Always, for a strong tremor", .strong)] {
            let item = NSMenuItem(title: title, action: #selector(chooseStabilization(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = value.rawValue; steady.addItem(item)
        }
        stabilization.submenu = steady
        menu.addItem(stabilization)
        let pace = NSMenuItem(title: "Gesture hold time", action: nil, keyEquivalent: "")
        let paces = NSMenu()
        for (title, value) in [("Quick (0.75×)", 0.75), ("Normal", 1.0), ("Slower (1.5×)", 1.5), ("Much slower (2×)", 2.0)] {
            let item = NSMenuItem(title: title, action: #selector(chooseTimeScale(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = value; paces.addItem(item)
        }
        pace.submenu = paces
        menu.addItem(pace)
        for (title, action) in [("Click by holding still (dwell)", #selector(toggleDwell)), ("One-handed commands only", #selector(toggleOneHanded)),
                                ("Reduce motion (no look-ahead)", #selector(toggleReduceMotion)), ("Keep the older shortcuts", #selector(toggleExtendedGrammar))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        return menu
    }

    private func apply(_ change: (inout InteractionProfile) -> Void) {
        var next = interaction
        change(&next)
        interaction = next
        engine.profile = next
        profileStore.save(next)
    }

    @objc func chooseStabilization(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = AccessibilityOptions.Stabilization(rawValue: raw) else { return }
        apply { $0.accessibility.stabilization = value }
    }

    @objc func chooseTimeScale(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        apply { $0.accessibility.timeScale = value }
    }

    @objc func toggleDwell() {
        apply { $0.accessibility.dwellClick = $0.accessibility.dwellClick == nil ? DwellConfig() : nil }
    }

    @objc func toggleOneHanded() { apply { $0.accessibility.oneHanded.toggle() } }

    @objc func toggleReduceMotion() { apply { $0.accessibility.reduceMotion.toggle() } }

    @objc func toggleExtendedGrammar() { apply { $0.grammar = $0.grammar == .extended ? .unified : .extended } }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        switch menu.title {
        case "Hologram": refreshHologramMenu(menu); return
        case "Plugins": refreshPluginsMenu(menu); return
        case "Pointing": refreshPointingMenu(menu); return
        case "Accessibility": break
        default: return
        }
        let a = interaction.accessibility
        for item in menu.items {
            switch item.action {
            case #selector(toggleDwell): item.state = a.dwellClick != nil ? .on : .off
            case #selector(toggleOneHanded): item.state = a.oneHanded ? .on : .off
            case #selector(toggleReduceMotion): item.state = a.reduceMotion ? .on : .off
            case #selector(toggleExtendedGrammar): item.state = interaction.grammar == .extended ? .on : .off
            default:
                guard let submenu = item.submenu else { continue }
                for choice in submenu.items {
                    if let raw = choice.representedObject as? String { choice.state = raw == a.stabilization.rawValue ? .on : .off }
                    if let scale = choice.representedObject as? Double { choice.state = scale == a.timeScale ? .on : .off }
                }
            }
        }
    }
}
