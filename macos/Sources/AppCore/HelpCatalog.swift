import Foundation
import Gestures
import Intent

/// The text of the help panel and the help window: what the person can do right now, short enough to read on the HUD. It is
/// built from the gesture grammar (the same table the tests and the onboarding practice read), the radial menu's items, which
/// include the plugins' commands, and the voice and pointing options that are switched on.
public enum HelpCatalog {
    static let short: [String: String] = [
        "aim": "Aim: point with one finger and hold to arm",
        "click": "Click: point, then open your palm",
        "minimize": "Minimize: after a click, close the palm into a fist",
        "scroll": "Scroll: raise two fingers and move up or down",
        "grab": "Move a window: pinch while aiming, move, open the pinch",
        "missionControl": "Mission Control: two fists, then two open palms",
        "closeTab": "Close a browser tab: two open palms, then two fists",
        "clickByFists": "Click: fist, palm, fist",
        "missionControlHeldPalm": "Mission Control: fist, then a held palm",
        "missionControlClap": "Mission Control: clap twice",
        "zoom": "Zoom: pinch with both hands, move them apart or together",
        "rotate": "Rotate: pinch with both hands, turn them",
        "flick": "Send a held window to the next screen: let go with a sideways flick",
        "toss": "Close a held window: let go with an upward toss",
        "push": "Dismiss: hold a palm still, push it at the camera",
        "swipeLeft": "Previous Space: sweep a held palm left",
        "swipeRight": "Next Space: sweep a held palm right",
        "radialMenu": "Radial menu: after a click, keep the palm open for a second"
    ]

    /// One line per thing the person can do, rules first. `radialItems` are the wedges the radial menu shows now, so a plugin
    /// that registered a command appears here by name.
    public static func lines(options: GestureOptions, radialItems: [RadialMenuItem], voiceEnabled: Bool, spatial: Bool) -> [String] {
        var out = ["Point aims · open palm opens · fist closes · pinch holds · two fingers scroll"]
        if spatial {
            out.append("Point along your line of sight to aim at any calibrated screen; far away it becomes an air trackpad")
        }
        for entry in GestureGrammar.entries(for: options) where entry.id != "aim" {
            out.append(short[entry.id] ?? "\(entry.name): \(entry.how)")
        }
        if options.stark {
            let wedges = radialItems.filter { $0.action != .builtin("help") }.map(\.title)
            out.append("Radial menu wedges: " + wedges.joined(separator: ", "))
            let plugins = radialItems.filter { if case .plugin = $0.action { return true } else { return false } }.map(\.title)
            if !plugins.isEmpty { out.append("Plugins on the menu: " + plugins.joined(separator: ", ")) }
            if radialItems.contains(where: { $0.action == .builtin("help") }) { out.append("Help: choose Help on the radial menu, or use the Help menu") }
        }
        if voiceEnabled {
            out.append("Voice: say \"Jarvis, …\" to open apps, control media, scroll, edit, click, zoom or rotate the front app, and change Spaces")
            out.append("Point with your hand and say \"close this\" or \"put that there\"; the hand-driven cursor is the voice target")
            out.append("Risky commands ask first: open palm (or Return) confirms, fist (or Esc) cancels")
            out.append("Voice also controls the surface: \"hands off\" pauses gestures, \"hands on\" resumes them, \"show commands\" opens this help")
        } else {
            out.append("Voice is off: Voice menu, Set up voice, to say \"Jarvis, …\"")
        }
        out.append("Esc pauses control at any time")
        return out
    }
}
