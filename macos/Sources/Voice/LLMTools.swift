import Foundation
import Intent

/// One tool the language model may call. The set is generated from the grammar's commands,
/// so the model can only ask for things Tony Stark already knows how to do.
public struct ToolDefinition: Equatable, Sendable {
    public var name: String
    public var description: String
    /// Argument name → JSON type ("string" or "integer"); all listed arguments are required.
    public var arguments: [String: String]
}

public struct ToolCall: Equatable, Sendable {
    public var name: String
    public var arguments: [String: String]

    public init(name: String, arguments: [String: String] = [:]) { self.name = name; self.arguments = arguments }
}

/// An optional language-model fallback for requests the grammar does not cover. It is off
/// unless the user turns it on and supplies an endpoint and key at runtime; none are in the
/// repository. A tool call it returns becomes a command that goes through the same owner,
/// presence, risk and confirmation checks as any other; it can never run a command itself.
public protocol LLMToolCaller: AnyObject {
    func propose(transcript: String, tools: [ToolDefinition], completion: @escaping (ToolCall?) -> Void)
}

public enum ToolSchema {
    public static let tools: [ToolDefinition] = [
        .init(name: "close_window", description: "Close the frontmost window.", arguments: [:]),
        .init(name: "close_tab", description: "Close the current tab.", arguments: [:]),
        .init(name: "new_tab", description: "Open a new tab.", arguments: [:]),
        .init(name: "new_window", description: "Open a new window.", arguments: [:]),
        .init(name: "minimize_window", description: "Minimize the frontmost window.", arguments: [:]),
        .init(name: "toggle_full_screen", description: "Enter or leave full screen.", arguments: [:]),
        .init(name: "hide_app", description: "Hide the frontmost app.", arguments: [:]),
        .init(name: "show_desktop", description: "Show the desktop.", arguments: [:]),
        .init(name: "mission_control", description: "Open Mission Control.", arguments: [:]),
        .init(name: "quit_app", description: "Quit an app by name.", arguments: ["app": "string"]),
        .init(name: "open_app", description: "Open an app by name.", arguments: ["app": "string"]),
        .init(name: "switch_to_app", description: "Bring a running app to the front.", arguments: ["app": "string"]),
        .init(name: "play_pause", description: "Play or pause media.", arguments: [:]),
        .init(name: "next_track", description: "Skip to the next track.", arguments: [:]),
        .init(name: "previous_track", description: "Go to the previous track.", arguments: [:]),
        .init(name: "volume_up", description: "Raise the volume by 1-16 steps.", arguments: ["steps": "integer"]),
        .init(name: "volume_down", description: "Lower the volume by 1-16 steps.", arguments: ["steps": "integer"]),
        .init(name: "mute", description: "Mute or unmute.", arguments: [:]),
        .init(name: "undo", description: "Undo.", arguments: [:]),
        .init(name: "redo", description: "Redo.", arguments: [:]),
        .init(name: "copy", description: "Copy the selection.", arguments: [:]),
        .init(name: "paste", description: "Paste.", arguments: [:]),
        .init(name: "select_all", description: "Select everything.", arguments: [:]),
        .init(name: "save", description: "Save the document.", arguments: [:]),
        .init(name: "delete", description: "Delete the selection.", arguments: [:]),
        .init(name: "send", description: "Send the message being written.", arguments: [:])
    ]

    /// The command for a tool call, or nil when the name is unknown or an argument is missing or invalid.
    public static func command(for call: ToolCall, appNames: [String]) -> Command? {
        guard let tool = tools.first(where: { $0.name == call.name }),
              Set(call.arguments.keys) == Set(tool.arguments.keys) else { return nil }
        func app() -> String? {
            guard let raw = call.arguments["app"] else { return nil }
            return appNames.first { $0.lowercased() == raw.lowercased().trimmingCharacters(in: .whitespaces) }
        }
        func steps() -> Int? { call.arguments["steps"].flatMap(Int.init).flatMap { (1...16).contains($0) ? $0 : nil } }
        switch call.name {
        case "close_window": return .spoken(.closeWindow(at: nil))
        case "close_tab": return .spoken(.closeTab)
        case "new_tab": return .spoken(.newTab)
        case "new_window": return .spoken(.newWindow)
        case "minimize_window": return .spoken(.minimizeWindow(at: nil))
        case "toggle_full_screen": return .spoken(.toggleFullScreen)
        case "hide_app": return .spoken(.hideApp)
        case "show_desktop": return .spoken(.showDesktop)
        case "mission_control": return .missionControl
        case "quit_app": return app().map { .spoken(.quitApp($0)) }
        case "open_app": return app().map { .spoken(.openApp($0)) }
        case "switch_to_app": return app().map { .spoken(.switchToApp($0)) }
        case "play_pause": return .spoken(.playPause)
        case "next_track": return .spoken(.nextTrack)
        case "previous_track": return .spoken(.previousTrack)
        case "volume_up": return steps().map { .spoken(.volumeUp(steps: $0)) }
        case "volume_down": return steps().map { .spoken(.volumeDown(steps: $0)) }
        case "mute": return .spoken(.mute)
        case "undo": return .spoken(.undo)
        case "redo": return .spoken(.redo)
        case "copy": return .spoken(.copy)
        case "paste": return .spoken(.paste)
        case "select_all": return .spoken(.selectAll)
        case "save": return .spoken(.save)
        case "delete": return .spoken(.delete)
        case "send": return .spoken(.send)
        default: return nil
        }
    }

    /// The tools as a JSON Schema array in the common function-calling shape, for an LLM client.
    public static func json() -> String {
        let entries = tools.map { tool -> String in
            let properties = tool.arguments.sorted { $0.key < $1.key }.map { "\"\($0.key)\": {\"type\": \"\($0.value)\"}" }.joined(separator: ", ")
            let required = tool.arguments.keys.sorted().map { "\"\($0)\"" }.joined(separator: ", ")
            return "{\"name\": \"\(tool.name)\", \"description\": \"\(tool.description)\", \"parameters\": {\"type\": \"object\", \"properties\": {\(properties)}, \"required\": [\(required)]}}"
        }
        return "[" + entries.joined(separator: ", ") + "]"
    }
}
