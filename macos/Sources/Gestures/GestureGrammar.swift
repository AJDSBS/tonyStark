import Foundation

/// The one grammar every Tony Stark gesture follows, written down as data so that the app's help text, the
/// onboarding practice and the tests all read the same table.
///
/// - **Point** aims. Every other gesture starts from a pointing hand.
/// - **Open palm opens**: it confirms (click) and opens (Mission Control).
/// - **Fist closes**: it dismisses (minimize) and closes (browser tab).
/// - **Pinch holds**: pinch to grab, move, open to let go.
/// - **Two fingers scroll.**
/// - **One hand works on the thing you point at; two hands work on the system.**
/// - **A palm held still is then moved** (pushed to dismiss, swept to change Space); **a held window is released with a stroke**
///   (to the side to send it to the next screen, upward to toss it away); **two pinching hands zoom and turn.**
/// The movement that finishes a step, for gestures whose pose alone does not tell them apart: sweeping a palm left or
/// right is the same pose as holding it still.
public enum GrammarMotion: String, Equatable {
    case spread, turn, flickSideways, tossUp, pushIn, sweepLeft, sweepRight, holdOpen
}

public struct GrammarStep: Equatable {
    public let hands: Int
    public let pose: Pose
    public let motion: GrammarMotion?
    public init(_ pose: Pose, hands: Int = 1, motion: GrammarMotion? = nil) { self.pose = pose; self.hands = hands; self.motion = motion }
}

public enum GrammarMeaning: String {
    case aim, open, close, hold, scroll
    /// A palm pushed away: the thing in front is sent away.
    case dismiss
    /// A palm swept to the side: move to the next one.
    case navigate
}

public struct GrammarEntry: Equatable {
    public let id: String
    public let name: String
    /// The command it produces, in the names the simulation scorecard uses.
    public let command: String
    public let steps: [GrammarStep]
    public let meaning: GrammarMeaning
    /// The entry this one deliberately continues (minimize continues click); a prefix is allowed only then.
    public let extends: String?
    /// Part of the core grammar. Entries that are not duplicate a command the core already has.
    public let core: Bool
    public let how: String
    /// One of the Stark gestures, which `GestureOptions.stark` turns on and off as a set.
    public var stark = false

    public var usesTwoHands: Bool { steps.contains { $0.hands == 2 } }
}

public enum GestureGrammar {
    public static let entries: [GrammarEntry] = [
        GrammarEntry(id: "aim", name: "Aim", command: "moveCursor", steps: [GrammarStep(.point)], meaning: .aim, extends: nil, core: true,
                     how: "Point with your index finger and hold for a moment to arm. Move your finger to move the cursor."),
        GrammarEntry(id: "click", name: "Click", command: "clickSelectingWindow", steps: [GrammarStep(.point), GrammarStep(.palm)],
                     meaning: .open, extends: "aim", core: true, how: "While aiming, open your palm."),
        GrammarEntry(id: "minimize", name: "Minimize window", command: "minimize",
                     steps: [GrammarStep(.point), GrammarStep(.palm), GrammarStep(.fist)], meaning: .close, extends: "click", core: true,
                     how: "After a click, close your open palm into a fist."),
        GrammarEntry(id: "scroll", name: "Scroll", command: "scroll", steps: [GrammarStep(.point), GrammarStep(.twoFingers)],
                     meaning: .scroll, extends: "aim", core: true, how: "While aiming, raise two fingers and move your hand up or down."),
        GrammarEntry(id: "grab", name: "Grab and move a window", command: "grab", steps: [GrammarStep(.point), GrammarStep(.pinch)],
                     meaning: .hold, extends: "aim", core: true, how: "While aiming, pinch thumb, index and middle fingertips; move; open the pinch to let go."),
        GrammarEntry(id: "missionControl", name: "Mission Control", command: "missionControl",
                     steps: [GrammarStep(.fist, hands: 2), GrammarStep(.palm, hands: 2)], meaning: .open, extends: nil, core: true,
                     how: "With both hands in view, make two fists, then open both palms."),
        GrammarEntry(id: "closeTab", name: "Close browser tab", command: "closeBrowserTab",
                     steps: [GrammarStep(.palm, hands: 2), GrammarStep(.fist, hands: 2)], meaning: .close, extends: nil, core: true,
                     how: "With both hands in view, show two open palms, then close them into fists."),
        GrammarEntry(id: "clickByFists", name: "Click (fist, palm, fist)", command: "click",
                     steps: [GrammarStep(.fist), GrammarStep(.palm), GrammarStep(.fist)], meaning: .open, extends: nil, core: false,
                     how: "Fist, then palm, then fist again within half a second."),
        GrammarEntry(id: "missionControlHeldPalm", name: "Mission Control with one hand", command: "missionControl",
                     steps: [GrammarStep(.fist), GrammarStep(.palm)], meaning: .open, extends: nil, core: false,
                     how: "Make a fist, then hold an open palm for about a second."),
        GrammarEntry(id: "missionControlClap", name: "Mission Control by clapping", command: "missionControl",
                     steps: [GrammarStep(.palm, hands: 2), GrammarStep(.palm, hands: 2)], meaning: .open, extends: nil, core: false,
                     how: "Clap both hands together twice, quickly."),
        GrammarEntry(id: "zoom", name: "Zoom", command: "zoom", steps: [GrammarStep(.pinch, hands: 2, motion: .spread)], meaning: .hold,
                     extends: nil, core: false, how: "Pinch with both hands and hold a moment, then move them apart or together.", stark: true),
        GrammarEntry(id: "rotate", name: "Rotate", command: "rotate", steps: [GrammarStep(.pinch, hands: 2, motion: .turn)], meaning: .hold,
                     extends: nil, core: false, how: "Pinch with both hands and hold a moment, then turn them around each other.", stark: true),
        GrammarEntry(id: "flick", name: "Flick a window to the next screen", command: "moveWindowToDisplay",
                     steps: [GrammarStep(.point), GrammarStep(.pinch), GrammarStep(.pinch, motion: .flickSideways)], meaning: .hold, extends: "grab",
                     core: false, how: "While you hold a window, let go with a fast stroke toward the screen beside it.", stark: true),
        GrammarEntry(id: "toss", name: "Toss a window to close it", command: "closeGrabbedWindow",
                     steps: [GrammarStep(.point), GrammarStep(.pinch), GrammarStep(.pinch, motion: .tossUp)], meaning: .hold, extends: "grab",
                     core: false, how: "While you hold a window, let go with a fast stroke upward.", stark: true),
        GrammarEntry(id: "push", name: "Push to dismiss", command: "dismiss", steps: [GrammarStep(.palm, motion: .pushIn)], meaning: .dismiss,
                     extends: nil, core: false, how: "Hold an open palm still, then push it at the camera and stop.", stark: true),
        GrammarEntry(id: "swipeLeft", name: "Previous Space", command: "switchSpace.left", steps: [GrammarStep(.palm, motion: .sweepLeft)],
                     meaning: .navigate, extends: nil, core: false, how: "Hold a flat palm still, then sweep it to the left in one stroke and stop.", stark: true),
        GrammarEntry(id: "swipeRight", name: "Next Space", command: "switchSpace.right", steps: [GrammarStep(.palm, motion: .sweepRight)],
                     meaning: .navigate, extends: nil, core: false, how: "Hold a flat palm still, then sweep it to the right in one stroke and stop.", stark: true),
        GrammarEntry(id: "radialMenu", name: "Radial menu", command: "radialMenu",
                     steps: [GrammarStep(.point), GrammarStep(.palm), GrammarStep(.palm, motion: .holdOpen)], meaning: .open, extends: "click", core: false,
                     how: "After a click, keep the palm open for a second. Move your hand toward a wedge and close your fist to choose it; push the palm to close the menu.",
                     stark: true)
    ]

    /// The entries in force for these options: the extras only when they are on, and one-handed use drops what needs two hands.
    public static func entries(for options: GestureOptions) -> [GrammarEntry] {
        entries.filter { entry in
            if options.oneHanded && entry.usesTwoHands { return false }
            if entry.stark { return options.stark }
            if entry.core { return true }
            if entry.id == "missionControlHeldPalm" { return options.fistThenPalmOpensMissionControl }
            return options.extraShortcuts
        }
    }

    /// Commands the core grammar (and the Stark gestures, when they are on) offers that these options leave without any gesture.
    public static func unreachableCommands(for options: GestureOptions) -> [String] {
        let reachable = Set(entries(for: options).map(\.command))
        return Set(entries.filter { $0.core || ($0.stark && options.stark) }.map(\.command)).subtracting(reachable).sorted()
    }

    /// Whether `entry` continues the entry `id`, directly or through the entries between them.
    private static func continues(_ entry: GrammarEntry, _ id: String, in set: [GrammarEntry]) -> Bool {
        var current = entry
        while let parent = current.extends {
            if parent == id { return true }
            guard let next = set.first(where: { $0.id == parent }) else { return false }
            current = next
        }
        return false
    }

    /// Everything that makes a set of entries inconsistent: two gestures with the same steps, a gesture that fires
    /// as a side effect of another without saying so, a command with two gestures, and an "open" that does not end
    /// on a palm or a "close" that does not end on a fist.
    public static func problems(in set: [GrammarEntry]) -> [String] {
        var out: [String] = []
        for (i, a) in set.enumerated() {
            for b in set[(i + 1)...] {
                if a.steps == b.steps { out.append("\(a.name) and \(b.name) use the same gesture") }
                for (short, long) in [(a, b), (b, a)] where short.steps.count < long.steps.count
                    && Array(long.steps.prefix(short.steps.count)) == short.steps && !continues(long, short.id, in: set) {
                    out.append("\(short.name) would fire in the middle of \(long.name)")
                }
            }
            if let parent = a.extends, !set.contains(where: { $0.id == parent }) { out.append("\(a.name) continues \(parent), which is not available") }
            if set.filter({ $0.command == a.command && $0.id != a.id }).count > 0 { out.append("\(a.command) has more than one gesture (\(a.name))") }
            switch (a.meaning, a.steps.last?.pose) {
            case (.open, let pose) where pose != .palm: out.append("\(a.name) opens something but does not end on an open palm")
            case (.close, let pose) where pose != .fist: out.append("\(a.name) closes something but does not end on a fist")
            default: break
            }
        }
        return Array(Set(out)).sorted()
    }

    /// The help card: one line per gesture in force, the rules first.
    public static func cheatSheet(for options: GestureOptions) -> String {
        var lines = ["Point aims. Open palm opens. Fist closes. Pinch holds. Two fingers scroll.",
                     "One hand works on what you point at; two hands work on the whole Mac."]
        if options.stark { lines.append("Stark: a held palm is pushed to dismiss and swept to change Space; a held window is flicked to another screen or tossed up to close; two pinching hands zoom and turn.") }
        for entry in entries(for: options) where entry.id != "aim" { lines.append("\(entry.name): \(entry.how)") }
        let missing = unreachableCommands(for: options)
        if !missing.isEmpty { lines.append("Not available with these settings: \(missing.joined(separator: ", ")).") }
        return lines.joined(separator: "\n")
    }
}
