import Foundation

/// The request a plugin receives: one JSON object on stdin for an external plugin, a value for an in-process one.
public struct PluginInvocation: Codable, Equatable, Sendable {
    public var protocolVersion = PluginInvocation.currentProtocol
    public var plugin: String
    /// The command's id within the plugin.
    public var command: String
    public var argument: String?

    public static let currentProtocol = 1

    public init(plugin: String, command: String, argument: String? = nil) { self.plugin = plugin; self.command = command; self.argument = argument }

    enum CodingKeys: String, CodingKey { case protocolVersion = "protocol", plugin, command, argument }
}

/// Something a plugin asks the host to do. `type` is one of notify, openURL, openApp, clipboard.
public struct PluginEffect: Codable, Equatable, Sendable {
    public var type: String
    public var text: String?
    public var url: String?
    public var name: String?

    public init(type: String, text: String? = nil, url: String? = nil, name: String? = nil) {
        self.type = type; self.text = text; self.url = url; self.name = name
    }

    /// The permission this effect needs, or nil for a type the host does not know.
    public var permission: PluginPermission? {
        switch type {
        case "notify": return .notify
        case "openURL": return .openURL
        case "openApp": return .openApp
        case "clipboard": return .clipboard
        default: return nil
        }
    }

    /// Whether the content is acceptable on its own, whatever the permissions: sizes, and web links only.
    public var isWellFormed: Bool {
        switch permission {
        case .notify, .clipboard: return !(text ?? "").isEmpty && (text ?? "").count <= 2000
        case .openURL:
            guard let url, url.count <= 2048, let parsed = URL(string: url), let scheme = parsed.scheme?.lowercased() else { return false }
            return (scheme == "https" || scheme == "http") && parsed.host?.isEmpty == false
        case .openApp: return !(name ?? "").isEmpty && (name ?? "").count <= 100 && !(name ?? "").contains("/")
        case nil: return false
        }
    }
}

public struct PluginResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var message: String?
    public var effects: [PluginEffect]?

    public init(ok: Bool, message: String? = nil, effects: [PluginEffect]? = nil) { self.ok = ok; self.message = message; self.effects = effects }

    public static let maximumEffects = 8
}

/// A plugin that runs inside the app. External plugins are described by their manifest alone.
public protocol StarkPlugin: AnyObject {
    var manifest: PluginManifest { get }
    func run(_ invocation: PluginInvocation) throws -> PluginResponse
}

/// Why a plugin command did not complete. Every case is reported to the user and none propagates into the app.
public enum PluginFailure: Error, Equatable, Sendable {
    case unknownCommand
    case needsPermission([PluginPermission])
    case busy
    case timedOut
    case crashed(signal: Int32)
    case exited(status: Int32)
    case outputTooLarge
    case invalidOutput(String)
    case launchFailed(String)
    case threw(String)

    public var message: String {
        switch self {
        case .unknownCommand: return "That plugin command is not installed."
        case .needsPermission(let missing): return "Needs permission: \(missing.map(\.rawValue).joined(separator: ", "))."
        case .busy: return "The plugin is still running."
        case .timedOut: return "The plugin took too long and was stopped."
        case .crashed(let signal): return "The plugin crashed (signal \(signal))."
        case .exited(let status): return "The plugin exited with status \(status)."
        case .outputTooLarge: return "The plugin produced too much output and was stopped."
        case .invalidOutput(let reason): return "The plugin's reply was not valid: \(reason)."
        case .launchFailed(let reason): return "The plugin could not start: \(reason)."
        case .threw(let reason): return "The plugin failed: \(reason)."
        }
    }
}
