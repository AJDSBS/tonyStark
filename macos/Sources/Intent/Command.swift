import Foundation

/// Everything Tony Stark can do to the computer. Gestures, voice and plugins map to these cases,
/// so the Actions layer has one vocabulary no matter where an intent came from.
///
/// | Recognized input                          | Command                                  |
/// | ----------------------------------------- | ---------------------------------------- |
/// | Point (armed), aiming                     | `moveCursor` (live only)                 |
/// | Two fingers raised, hand moving vertically | `scroll` (live only)                     |
/// | Point → open palm                         | `click` with `selectWindow`              |
/// | Palm → fist after selecting               | `minimizeSelectedWindow`                 |
/// | Fist → palm → fist                        | `click`                                  |
/// | Clap twice; two fists → two palms; fist, then held palm | `missionControl`          |
/// | Two palms → two fists                     | `closeBrowserTab` (tab, or window if repeated) |
/// | Three-finger pinch, move, open            | `grabWindow`, `dragWindow`, `releaseWindow` |
/// | Two pinching hands moving apart / turning | `zoom`, `rotate` (continuous)             |
/// | Grabbed window flicked toward a screen    | `moveWindowToDisplay`                      |
/// | Grabbed window tossed away                | `closeGrabbedWindow`                       |
/// | Open palm pushed at the camera            | `dismiss`                                  |
/// | Flat hand swept sideways                  | `switchSpace`                              |
/// | A plugin's command, from the radial menu  | `plugin`                                   |
/// | Owner's voice ("Jarvis, …"), see Voice    | `spoken`, `scroll`, `click`, `missionControl`, `zoom`, `rotate`, `dismiss`, `switchSpace`, `plugin` |
public enum Command: Equatable {
    case moveCursor(CGPoint)
    case scroll(Int32, at: CGPoint)
    case click(at: CGPoint, selectWindow: Bool)
    case minimizeSelectedWindow
    case missionControl
    case grabWindow(at: CGPoint)
    case dragWindow(to: CGPoint)
    case releaseWindow
    case clearSelection
    case closeBrowserTab
    /// Multiplicative size change since the last command of this kind (1.02 grows by 2%) about a point on screen.
    case zoom(Double, at: CGPoint)
    /// Rotation since the last command of this kind in radians, counter-clockwise positive, about a point on screen.
    case rotate(Double, at: CGPoint)
    /// Sends the grabbed (or else selected) window to another display.
    case moveWindowToDisplay(DisplayID)
    /// Closes the window that was just grabbed and tossed.
    case closeGrabbedWindow
    /// Dismisses the front transient thing: the radial menu, a HUD panel, a notification, or a sheet (Escape).
    case dismiss
    case switchSpace(SpaceDirection)
    /// Runs a command a plugin registered; the Plugins module executes it.
    case plugin(id: String, argument: String?)
    case spoken(SpokenCommand)
}

public enum SpaceDirection: String, Equatable, Codable, Sendable { case left, right }

public enum CommandOutcome: Equatable {
    case done
    /// Nothing was done because an identical command is already in flight.
    case ignored
    /// The command could not run; the text is safe to show the user.
    case failed(String)
}

/// The browser window a close gesture would act on.
public struct BrowserCloseCandidate: Equatable {
    public let name: String
    /// True when a repeat within the repeat window turns this into a window close.
    public let closesWindow: Bool
    public init(name: String, closesWindow: Bool) { self.name = name; self.closesWindow = closesWindow }
}

/// The seam between Intent and Actions. Intent decides what to do; an executor
/// does it. The macOS implementation lives in Actions; replay and tests use a recorder.
public protocol CommandExecutor: AnyObject {
    func perform(_ command: Command) -> CommandOutcome

    /// Resolves and remembers the browser window a close gesture would act on, or nil.
    func prepareBrowserClose(at time: Double) -> BrowserCloseCandidate?
    func forgetPreparedBrowserClose()
    /// Cancels an in-flight close, forgets the prepared window, and ends a tab-then-window repeat.
    func cancelBrowserClose()
    /// Called with the result of a close once the asynchronous command finishes.
    var browserCloseReport: ((String) -> Void)? { get set }
    /// The window under a screen point, for the hologram's mid-air preview. Nil when it cannot be resolved (and in replay).
    func windowPreview(at point: CGPoint) -> WindowPreview?
}

extension CommandExecutor {
    public func windowPreview(at point: CGPoint) -> WindowPreview? { nil }
}
