import Foundation

/// What a plugin may ask the host to do on its behalf. A plugin runs as the user, so these gate the effects the host performs
/// for it, not what its own process can reach; the permission model and its limits are in docs/plugins.md.
public enum PluginPermission: String, Codable, CaseIterable, Comparable, Sendable {
    case notify
    case openURL
    case openApp
    case clipboard

    public static func < (a: PluginPermission, b: PluginPermission) -> Bool { a.rawValue < b.rawValue }
}

/// One command a plugin adds. It becomes a wedge in the radial menu and, with phrases, a voice command.
public struct PluginCommandSpec: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// An SF Symbol name.
    public var symbol: String
    public var phrases: [String]?
    public var permissions: [PluginPermission]?

    public init(id: String, title: String, symbol: String, phrases: [String]? = nil, permissions: [PluginPermission]? = nil) {
        self.id = id; self.title = title; self.symbol = symbol; self.phrases = phrases; self.permissions = permissions
    }

    public var declaredPermissions: Set<PluginPermission> { Set(permissions ?? []) }
}

/// How an external plugin runs: an executable inside its folder that reads one JSON request on stdin and writes one JSON response on stdout.
public struct PluginLaunch: Codable, Equatable, Sendable {
    public var executable: String
    public var arguments: [String]?
    public var timeoutSeconds: Double?

    public init(executable: String, arguments: [String]? = nil, timeoutSeconds: Double? = nil) {
        self.executable = executable; self.arguments = arguments; self.timeoutSeconds = timeoutSeconds
    }

    public static let defaultTimeout = 5.0
    public static let maximumTimeout = 30.0

    public var timeout: Double { max(0.1, min(Self.maximumTimeout, timeoutSeconds ?? Self.defaultTimeout)) }
}

/// The contents of `plugin.json`.
public struct PluginManifest: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    /// Absent for plugins that run inside the app.
    public var run: PluginLaunch?
    public var commands: [PluginCommandSpec]

    public init(id: String, name: String, version: String, run: PluginLaunch? = nil, commands: [PluginCommandSpec]) {
        self.id = id; self.name = name; self.version = version; self.run = run; self.commands = commands
    }

    public static let maximumCommands = 8
    public static let maximumPhrasesPerCommand = 5
    public static let maximumManifestBytes = 64 * 1024

    /// The id the engine's `Command.plugin` and the radial menu use for one of this plugin's commands.
    public func fullID(of command: PluginCommandSpec) -> String { "\(id).\(command.id)" }

    static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// Structural problems that do not depend on other plugins: malformed ids, empty or oversized fields, a launch path
    /// that leaves the plugin's folder.
    public var structuralProblems: [String] {
        var out: [String] = []
        let segment = "[a-z0-9]+(-[a-z0-9]+)*"
        if !Self.matches(id, "^\(segment)(\\.\(segment))+$") || id.count > 80 { out.append("plugin id \"\(id)\" must be lowercase dotted segments such as com.example.notes") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty || name.count > 60 { out.append("name must be 1 to 60 characters") }
        if !Self.matches(version, "^[0-9]+(\\.[0-9]+){0,2}([-+][0-9A-Za-z.-]+)?$") { out.append("version \"\(version)\" is not a version number") }
        if commands.isEmpty { out.append("a plugin adds at least one command") }
        if commands.count > Self.maximumCommands { out.append("at most \(Self.maximumCommands) commands") }
        if let run {
            let parts = run.executable.split(separator: "/", omittingEmptySubsequences: false)
            if run.executable.isEmpty || run.executable.hasPrefix("/") || run.executable.hasPrefix("~") || parts.contains("..") || run.executable.contains("\0") {
                out.append("executable \"\(run.executable)\" must be a relative path inside the plugin folder")
            }
            if (run.arguments ?? []).count > 16 || (run.arguments ?? []).contains(where: { $0.count > 256 || $0.contains("\0") }) { out.append("too many or too long arguments") }
        }
        var seen = Set<String>()
        for command in commands {
            if !Self.matches(command.id, "^\(segment)$") || command.id.count > 40 { out.append("command id \"\(command.id)\" must be lowercase letters, digits and hyphens") }
            if !seen.insert(command.id).inserted { out.append("command id \"\(command.id)\" is used twice") }
            if command.title.trimmingCharacters(in: .whitespaces).isEmpty || command.title.count > 32 { out.append("title of \(command.id) must be 1 to 32 characters") }
            if !Self.matches(command.symbol, "^[A-Za-z0-9.]{1,60}$") { out.append("symbol of \(command.id) is not an SF Symbol name") }
            let phrases = command.phrases ?? []
            if phrases.count > Self.maximumPhrasesPerCommand { out.append("at most \(Self.maximumPhrasesPerCommand) phrases per command") }
            if phrases.contains(where: { VoicePhrase.normalized($0).isEmpty || $0.count > 60 }) { out.append("phrases of \(command.id) must be 1 to 60 characters") }
        }
        return out
    }
}

/// A spoken phrase that runs a plugin command.
public struct VoicePhrase: Equatable, Sendable {
    public var phrase: String
    public var commandID: String

    public init(phrase: String, commandID: String) { self.phrase = phrase; self.commandID = commandID }

    public static func normalized(_ phrase: String) -> String {
        phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

/// What the user has allowed each plugin to do, by plugin id. Saved by the app next to its other settings.
public struct PluginGrants: Codable, Equatable, Sendable {
    public var allowed: [String: Set<PluginPermission>]

    public init(allowed: [String: Set<PluginPermission>] = [:]) { self.allowed = allowed }

    public func permissions(for pluginID: String) -> Set<PluginPermission> { allowed[pluginID] ?? [] }
}
