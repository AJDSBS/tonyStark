import Foundation

/// Everything Tony Stark can do to the computer. Gestures map to these today;
/// voice and other inputs will map to the same cases, so the Actions layer has
/// one vocabulary no matter where an intent came from.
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
/// | Owner's voice ("Jarvis, …"), see Voice    | `spoken`, and `scroll`, `click`, `missionControl` |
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
    case spoken(SpokenCommand)
}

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
}
