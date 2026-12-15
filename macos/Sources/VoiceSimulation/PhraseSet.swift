import Foundation
import Intent
import Voice

/// Hand-written requests and non-requests for the grammar suite, phrased the way people talk
/// rather than copied from the grammar's patterns. Expected outcomes use `PhraseSet.canonical`.
public enum PhraseSet {
    public static let positives: [(String, String)] = [
        ("close the window", "closeWindow"), ("close this window", "closeWindow@pointer"), ("please close the window", "closeWindow"),
        ("could you close the window for me", "closeWindow"), ("shut the window", "closeWindow"), ("close that", "closeWindow@pointer"),
        ("close it", "closeWindow@pointer"), ("um close the current window", "closeWindow"), ("close the active window please", "closeWindow"),
        ("close this", "closeWindow@pointer"), ("close that window", "closeWindow@pointer"), ("can you close this window", "closeWindow@pointer"),
        ("close the tab", "closeTab"), ("close this tab", "closeTab"), ("close the current tab", "closeTab"), ("shut this tab", "closeTab"),
        ("please close the tab now", "closeTab"), ("open a new tab", "newTab"), ("new tab", "newTab"), ("open new tab please", "newTab"),
        ("open a new window", "newWindow"), ("new window", "newWindow"), ("minimize the window", "minimize"), ("minimize this window", "minimize@pointer"),
        ("minimize", "minimize"), ("minimise this", "minimize@pointer"), ("minimize that window", "minimize@pointer"),
        ("make it full screen", "fullScreen"), ("go full screen", "fullScreen"), ("full screen", "fullScreen"), ("exit full screen", "fullScreen"),
        ("make this window full screen", "fullScreen"), ("hide this app", "hideApp"), ("hide the app", "hideApp"), ("hide", "hideApp"),
        ("show the desktop", "showDesktop"), ("show me the desktop", "showDesktop"), ("go to the desktop", "showDesktop"),
        ("show mission control", "missionControl"), ("open mission control", "missionControl"), ("mission control", "missionControl"),
        ("show me all windows", "missionControl"), ("quit spotify", "quitApp:Spotify"), ("quit safari", "quitApp:Safari"),
        ("exit slack", "quitApp:Slack"), ("close spotify", "quitApp:Spotify"), ("quit this app", "quitApp"), ("quit the app", "quitApp"),
        ("quit", "quitApp"), ("close the music app", "quitApp:Music"), ("quit google chrome", "quitApp:Google Chrome"),
        ("open safari", "openApp:Safari"), ("open the mail app", "openApp:Mail"), ("launch spotify", "openApp:Spotify"),
        ("open notes", "openApp:Notes"), ("start terminal", "openApp:Terminal"), ("open system settings", "openApp:System Settings"),
        ("please open calendar", "openApp:Calendar"), ("open visual studio code", "openApp:Visual Studio Code"), ("open xcode", "openApp:Xcode"),
        ("can you open messages", "openApp:Messages"), ("bring up finder", "openApp:Finder"), ("open face time", "openApp:FaceTime"),
        ("open the app store", "openApp:App Store"), ("switch to finder", "switchApp:Finder"), ("switch to music", "switchApp:Music"),
        ("go to safari", "switchApp:Safari"), ("switch to slack please", "switchApp:Slack"), ("show me mail", "switchApp:Mail"),
        ("go back to chrome", "switchApp:Chrome"), ("change to notes", "switchApp:Notes"), ("jump to terminal", "switchApp:Terminal"),
        ("play", "playPause"), ("pause", "playPause"), ("pause the music", "playPause"), ("play the music", "playPause"),
        ("resume playback", "playPause"), ("stop the music", "playPause"), ("pause the video", "playPause"), ("pause it", "playPause"),
        ("resume", "playPause"), ("play music", "playPause"), ("next song", "nextTrack"), ("next track", "nextTrack"), ("next", "nextTrack"),
        ("skip this song", "nextTrack"), ("skip", "nextTrack"), ("play the next song", "nextTrack"), ("skip this track", "nextTrack"),
        ("previous track", "previousTrack"), ("previous song", "previousTrack"), ("go to the previous track", "previousTrack"),
        ("play the previous song", "previousTrack"), ("last song", "previousTrack"), ("go back a song", "previousTrack"),
        ("turn the volume up", "volumeUp:2"), ("volume up", "volumeUp:2"), ("turn it up", "volumeUp:2"), ("turn it up a bit", "volumeUp:1"),
        ("turn the volume up three", "volumeUp:3"), ("volume up five", "volumeUp:5"), ("louder", "volumeUp:2"), ("make it louder", "volumeUp:2"),
        ("raise the volume", "volumeUp:2"), ("increase the volume by four", "volumeUp:4"), ("turn up the music", "volumeUp:2"),
        ("turn the volume down", "volumeDown:2"), ("volume down", "volumeDown:2"), ("turn it down a bit", "volumeDown:1"),
        ("volume down three", "volumeDown:3"), ("quieter", "volumeDown:2"), ("make it quieter", "volumeDown:2"),
        ("lower the volume", "volumeDown:2"), ("turn it down a little", "volumeDown:1"), ("decrease the volume by two", "volumeDown:2"),
        ("turn down the sound", "volumeDown:2"), ("mute", "mute"), ("mute the sound", "mute"), ("unmute", "mute"), ("mute it", "mute"),
        ("scroll down", "scroll:-240"), ("scroll up", "scroll:240"), ("scroll down a little", "scroll:-120"), ("scroll up a bit", "scroll:120"),
        ("scroll down five times", "scroll:-1200"), ("scroll up two pages", "scroll:480"), ("page down", "scroll:-240"), ("page up", "scroll:240"),
        ("scroll down a lot", "scroll:-960"), ("please scroll down", "scroll:-240"), ("scroll down by three", "scroll:-720"),
        ("undo", "undo"), ("undo that", "undo"), ("redo", "redo"), ("redo that", "redo"), ("copy", "copy"), ("copy this", "copy"),
        ("copy that", "copy"), ("paste", "paste"), ("paste it", "paste"), ("paste it here", "paste"), ("select all", "selectAll"),
        ("select everything", "selectAll"), ("save", "save"), ("save the file", "save"), ("save this document", "save"), ("save it", "save"),
        ("save changes", "save"), ("delete", "delete"), ("delete this", "delete"), ("delete that file", "delete"), ("delete it", "delete"),
        ("move this to the trash", "delete"), ("send", "send"), ("send it", "send"), ("send the message", "send"), ("send this email", "send"),
        ("send the reply", "send"), ("click", "click@pointer"), ("click here", "click@pointer"), ("click on that", "click@pointer"),
        ("click this", "click@pointer"), ("put that there", "moveWindow@pointer"), ("move this here", "moveWindow@pointer"),
        ("move that over there", "moveWindow@pointer"), ("put this window there", "moveWindow@pointer"), ("drag this there", "moveWindow@pointer"),
        ("dismiss", "dismiss"), ("escape", "dismiss"), ("close this menu", "dismiss"),
        ("next space", "space:right"), ("go to the next space", "space:right"), ("previous space", "space:left"), ("space left", "space:left"),
        ("zoom in", "zoomIn@pointer"), ("zoom out", "zoomOut@pointer"), ("make it bigger", "zoomIn@pointer"), ("make it smaller", "zoomOut@pointer"),
        ("rotate left", "rotateLeft@pointer"), ("rotate right", "rotateRight@pointer"), ("rotate clockwise", "rotateRight@pointer"),
        ("hands off", "meta.pauseGestures"), ("pause gestures", "meta.pauseGestures"), ("turn hand control off", "meta.pauseGestures"),
        ("hands on", "meta.resumeGestures"), ("resume gestures", "meta.resumeGestures"), ("turn hand control on", "meta.resumeGestures"),
        ("help", "meta.showHelp"), ("show commands", "meta.showHelp"), ("what can i say", "meta.showHelp"),
        ("cancel", "meta.cancel"), ("never mind", "meta.cancel"), ("forget it", "meta.cancel"), ("nevermind", "meta.cancel"), ("stop", "meta.cancel"),
        ("cancel that", "meta.cancel"), ("start guest mode", "meta.guest:1800"), ("start guest mode for ten minutes", "meta.guest:600"),
        ("turn on guest mode for an hour", "meta.guest:3600"), ("enable guest mode for two hours", "meta.guest:7200"),
        ("end guest mode", "meta.endGuest"), ("turn off guest mode", "meta.endGuest"), ("stop guest mode", "meta.endGuest"),
        ("kill this window", "closeWindow@pointer"), ("get rid of this tab", "closeTab"), ("crank it up", "volumeUp:2"),
        ("go down the page", "scroll:-240"), ("show my desktop", "showDesktop"), ("fire up spotify", "openApp:Spotify")
    ]

    /// Things people say near a computer that must not become commands.
    public static let negatives: [String] = [
        "the window is closed", "i closed the window yesterday", "did you see the new tab design", "my volume of work is huge",
        "i need to close the deal", "close the door when you leave", "the music was great last night", "safari was a fun trip",
        "we should scroll through the photos later", "next week works for me", "the last song was my favorite", "i paused for a second",
        "she sent the message already", "don't delete my files", "they copied my homework", "i want to save money",
        "the desktop is a mess", "mission control to major tom", "open the door please", "turn left at the light",
        "the quick brown fox jumps over the lazy dog", "it is really quiet in here", "that was louder than expected",
        "can you hear me", "what time is it", "i'm going to the store", "the meeting moved to thursday", "pass the salt please",
        "travis said he would be late", "i need to service the car", "i'm nervous about the exam", "the harvest was early",
        "the train was delayed again", "please keep the noise down", "remind me to call the dentist", "he spent the afternoon fixing his bike",
        "our flight lands after midnight", "the score was tied", "turn the page", "full of energy today", "the screen is cracked",
        "she minimized the risk", "i quit my job", "they left the app store", "hide and seek", "click your heels",
        "put the kettle on", "move the car please", "there there it's okay", "this is that", "here we go again", "that's it",
        "it's over there", "stop it you two", "no way", "cancel culture is weird", "the tab came to forty dollars",
        "he plays the piano", "mute swans are white", "undo the knot", "send in the clowns", "save the date", "select a winner",
        "paste the wallpaper", "copy that roger", "redo the bathroom", "delete the history of rome", "volume three of the encyclopedia",
        "i'd like a new window seat", "close friends only", "open source software", "switch the lights off", "go to bed"
    ]

    /// A stable name for what a route produced, so expectations can be written by hand.
    public static func canonical(_ result: RouteResult) -> String {
        switch result {
        case .unrecognized: return "none"
        case .ambiguous: return "ask"
        case .meta(let meta, _):
            switch meta {
            case .cancel: return "meta.cancel"
            case .startGuestSession(let seconds): return "meta.guest:\(Int(seconds))"
            case .endGuestSession: return "meta.endGuest"
            case .pauseGestures: return "meta.pauseGestures"
            case .resumeGestures: return "meta.resumeGestures"
            case .showHelp: return "meta.showHelp"
            }
        case .command(let template, _, _):
            switch template {
            case .closeWindowAtPointer: return "closeWindow@pointer"
            case .minimizeWindowAtPointer: return "minimize@pointer"
            case .clickAtPointer: return "click@pointer"
            case .moveWindow: return "moveWindow@pointer"
            case .scrollAtPointer(let pixels): return "scroll:\(pixels)"
            case .zoomAtPointer(let factor): return factor >= 1 ? "zoomIn@pointer" : "zoomOut@pointer"
            case .rotateAtPointer(let radians): return radians >= 0 ? "rotateLeft@pointer" : "rotateRight@pointer"
            case .fixed(let command): return canonical(command)
            }
        }
    }

    public static func canonical(_ command: Command) -> String {
        switch command {
        case .missionControl: return "missionControl"
        case .scroll(let pixels, _): return "scroll:\(pixels)"
        case .click: return "click@pointer"
        case .dismiss: return "dismiss"
        case .switchSpace(let direction): return "space:\(direction.rawValue)"
        case .zoom(let factor, _): return factor >= 1 ? "zoomIn" : "zoomOut"
        case .rotate(let radians, _): return radians >= 0 ? "rotateLeft" : "rotateRight"
        case .spoken(let spoken):
            switch spoken {
            case .closeWindow(let p): return p == nil ? "closeWindow" : "closeWindow@pointer"
            case .closeTab: return "closeTab"
            case .newTab: return "newTab"
            case .newWindow: return "newWindow"
            case .minimizeWindow(let p): return p == nil ? "minimize" : "minimize@pointer"
            case .toggleFullScreen: return "fullScreen"
            case .hideApp: return "hideApp"
            case .showDesktop: return "showDesktop"
            case .quitApp(let name): return name.map { "quitApp:\($0)" } ?? "quitApp"
            case .openApp(let name): return "openApp:\(name)"
            case .switchToApp(let name): return "switchApp:\(name)"
            case .playPause: return "playPause"
            case .nextTrack: return "nextTrack"
            case .previousTrack: return "previousTrack"
            case .volumeUp(let n): return "volumeUp:\(n)"
            case .volumeDown(let n): return "volumeDown:\(n)"
            case .mute: return "mute"
            case .undo: return "undo"
            case .redo: return "redo"
            case .copy: return "copy"
            case .paste: return "paste"
            case .selectAll: return "selectAll"
            case .save: return "save"
            case .delete: return "delete"
            case .send: return "send"
            case .moveWindow: return "moveWindow@pointer"
            }
        default: return "gesture"
        }
    }
}
