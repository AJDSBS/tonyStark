import Foundation

/// What a radial menu item does when chosen. Built-in items name a command of the gesture grammar
/// (`GrammarEntry.command`); plugin items name a command a plugin registered.
public enum MenuAction: Equatable, Codable, Sendable {
    case builtin(String)
    case plugin(String)
}

/// One wedge of the radial menu. `symbol` is an SF Symbol name; renderers without symbols draw the title.
public struct RadialMenuItem: Equatable, Codable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var action: MenuAction

    public init(id: String, title: String, symbol: String, action: MenuAction) {
        self.id = id; self.title = title; self.symbol = symbol; self.action = action
    }

    /// The built-in wedges, in clockwise order from the top.
    public static let defaults: [RadialMenuItem] = [
        RadialMenuItem(id: "missionControl", title: "Mission Control", symbol: "rectangle.3.group", action: .builtin("missionControl")),
        RadialMenuItem(id: "spaceRight", title: "Next Space", symbol: "arrow.right.square", action: .builtin("switchSpace.right")),
        RadialMenuItem(id: "minimize", title: "Minimize", symbol: "arrow.down.right.and.arrow.up.left", action: .builtin("minimize")),
        RadialMenuItem(id: "closeTab", title: "Close Tab", symbol: "xmark.square", action: .builtin("closeBrowserTab")),
        RadialMenuItem(id: "spaceLeft", title: "Previous Space", symbol: "arrow.left.square", action: .builtin("switchSpace.left")),
        RadialMenuItem(id: "dismiss", title: "Dismiss", symbol: "xmark.circle", action: .builtin("dismiss"))
    ]

    /// Shows the gesture and voice cheat sheet. It is not part of `defaults`; the app adds it after them, before the plugins' items.
    public static let help = RadialMenuItem(id: "help", title: "Help", symbol: "questionmark.circle", action: .builtin("help"))
}

/// The window being held in mid-air. The HUD draws it as a hologram that follows the hand.
public struct WindowPreview: Equatable, Sendable {
    public var windowID: UInt32?
    public var title: String
    public var appName: String
    /// The window's frame on its display in global desktop points when it was grabbed.
    public var frame: CGRect
    public var displayID: DisplayID

    public init(windowID: UInt32? = nil, title: String, appName: String, frame: CGRect, displayID: DisplayID) {
        self.windowID = windowID; self.title = title; self.appName = appName; self.frame = frame; self.displayID = displayID
    }
}

/// Everything the HUD needs to know about the Stark gestures, in the order it happens. Positions are global desktop points.
/// The engine emits these; the HUD (and its sound design) reacts. They never act on the computer.
public enum HologramEvent: Equatable, Sendable {
    /// A gesture was recognized; `id` is a `GrammarEntry.id` (or "radialMenu"). Drives the confirmation cue.
    case recognized(String)
    case radialOpened(center: CGPoint, items: [RadialMenuItem])
    /// The wedge the hand points at, or nil while it is in the dead zone at the centre.
    case radialHighlighted(Int?)
    case radialConfirmed(Int)
    case radialClosed
    case windowLifted(WindowPreview)
    case windowMoved(to: CGPoint)
    case windowSent(to: DisplayID)
    /// The release velocity in points per second, carried in a `CGPoint` because Linux has no `CGVector`.
    case windowTossed(velocity: CGPoint)
    case windowDropped
    /// Cumulative zoom factor (1 = unchanged) and rotation in radians since the two-hand transform began.
    case transform(zoom: Double, rotation: Double, center: CGPoint)
    case transformEnded
    case dismissed
    case spaceSwiped(SpaceDirection)
    /// A question is waiting for a gesture (the confirm step of a risky spoken command). `prompt` says how to answer.
    case confirmationAsked(prompt: String)
    /// The question was answered by a gesture (`true` confirms) or went away some other way (nil: a key, a timeout, a new request).
    case confirmationEnded(confirmed: Bool?)
    /// The gesture and voice cheat sheet, one line each; shown until `helpHidden` or a timeout.
    case helpShown([String])
    case helpHidden
    /// A short voice-control status (wake, what was heard, result), already formatted for display.
    /// Voice emits it through the same holographic surface as gestures so it is not a menu-bar-only input.
    case voiceStatus(String)
}

extension IntentPresenter {
    /// Presenters that draw no hologram ignore the events.
    public func hologram(_ event: HologramEvent) {}
}
