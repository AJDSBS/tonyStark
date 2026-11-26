import Foundation

/// Commands that only a spoken request produces. They reach the Actions layer as
/// `Command.spoken`, next to the gesture commands, so every input shares one executor.
/// A point, where present, is the on-screen target a deictic word ("this", "there")
/// resolved to; nil means the frontmost window or application.
public enum SpokenCommand: Equatable, Sendable {
    case closeWindow(at: CGPoint?)
    case closeTab
    case newTab
    case newWindow
    case minimizeWindow(at: CGPoint?)
    case toggleFullScreen
    case hideApp
    case showDesktop
    /// nil quits the frontmost application.
    case quitApp(String?)
    case openApp(String)
    case switchToApp(String)
    case playPause
    case nextTrack
    case previousTrack
    /// Volume key presses, each about one sixteenth of the range.
    case volumeUp(steps: Int)
    case volumeDown(steps: Int)
    case mute
    case undo
    case redo
    case copy
    case paste
    case selectAll
    case save
    /// Forward delete of the selection (Command-Delete in Finder, Delete elsewhere).
    case delete
    /// Return in the focused field, which sends in most messaging apps.
    case send
    /// Moves the window under `from` so the same point lands at `to`.
    case moveWindow(from: CGPoint, to: CGPoint)
}
