import Foundation
import Gestures
import Intent

/// A plugin that was not installed, and why.
public struct PluginRejection: Equatable, Sendable {
    public var source: String
    public var problems: [String]
}

/// One installed command.
public struct RegisteredCommand {
    public var id: String
    public var pluginID: String
    public var spec: PluginCommandSpec
    public var manifest: PluginManifest
    public var directory: URL?
    public var inProcess: (any StarkPlugin)?

    public var permissions: Set<PluginPermission> { spec.declaredPermissions }
}

/// What every installed plugin may not collide with: the engine's commands, the gesture grammar's command names and
/// ids, and the built-in radial menu entries.
public enum ReservedNames {
    public static let builtInCommands = [
        "moveCursor", "scroll", "click", "minimizeSelectedWindow", "missionControl", "grabWindow", "dragWindow", "releaseWindow", "clearSelection",
        "closeBrowserTab", "zoom", "rotate", "moveWindowToDisplay", "closeGrabbedWindow", "dismiss", "switchSpace", "plugin"
    ]

    public static func all() -> Set<String> {
        var names = Set(builtInCommands)
        for entry in GestureGrammar.entries { names.insert(entry.command); names.insert(entry.id) }
        for item in RadialMenuItem.defaults {
            names.insert(item.id)
            if case .builtin(let name) = item.action { names.insert(name) }
        }
        return Set(names.map { $0.lowercased() })
    }
}

/// Discovers plugins, checks their manifests, and keeps the commands that may run. Registered commands appear in the radial
/// menu (one wedge each, so a plugin never adds a gesture) and as voice phrases. Thread safe: the app reads it from the
/// main thread while plugins run on a queue.
public final class PluginRegistry: @unchecked Sendable {
    public static let maximumRadialItems = 6
    public static let manifestName = "plugin.json"

    private let lock = NSLock()
    private var commands: [String: RegisteredCommand] = [:]
    private var order: [String] = []
    private var pluginIDs: [String] = []
    private var phrases: [String: String] = [:]
    private var rejected: [PluginRejection] = []
    private var granted = PluginGrants()
    private let reserved: Set<String>

    public init(grants: PluginGrants = PluginGrants(), reserved: Set<String> = ReservedNames.all()) {
        granted = grants; self.reserved = reserved
    }

    public var grants: PluginGrants {
        get { lock.lock(); defer { lock.unlock() }; return granted }
        set { lock.lock(); granted = newValue; lock.unlock() }
    }

    public var rejections: [PluginRejection] { lock.lock(); defer { lock.unlock() }; return rejected }
    public var installedPluginIDs: [String] { lock.lock(); defer { lock.unlock() }; return pluginIDs }

    /// Reads every `<folder>/*/plugin.json`, in name order so the result does not depend on directory enumeration.
    @discardableResult
    public func discover(in folder: URL) -> [String] {
        let entries = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var installed: [String] = []
        for directory in entries {
            let manifestURL = directory.appendingPathComponent(Self.manifestName)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { continue }
            let attributes = try? FileManager.default.attributesOfItem(atPath: manifestURL.path)
            guard ((attributes?[.size] as? NSNumber)?.intValue ?? 0) <= PluginManifest.maximumManifestBytes,
                  let data = try? Data(contentsOf: manifestURL) else {
                reject(directory.lastPathComponent, ["plugin.json is missing, unreadable or larger than \(PluginManifest.maximumManifestBytes) bytes"]); continue
            }
            let manifest: PluginManifest
            do { manifest = try JSONDecoder().decode(PluginManifest.self, from: data) } catch {
                reject(directory.lastPathComponent, ["plugin.json is not a valid manifest (unknown permission or missing field?)"]); continue
            }
            if register(manifest, directory: directory) { installed.append(manifest.id) }
        }
        return installed
    }

    /// Installs a manifest from a folder. Returns false, recording why, when it breaks a rule.
    @discardableResult
    public func register(_ manifest: PluginManifest, directory: URL) -> Bool {
        var problems = manifest.structuralProblems
        if manifest.run == nil { problems.append("an external plugin needs a run section") }
        if let run = manifest.run, problems.isEmpty {
            let root = directory.resolvingSymlinksInPath()
            let executable = root.appendingPathComponent(run.executable).resolvingSymlinksInPath()
            if !executable.path.hasPrefix(root.path + "/") { problems.append("executable resolves outside the plugin folder") }
            else if !FileManager.default.isExecutableFile(atPath: executable.path) { problems.append("executable is missing or not executable") }
        }
        return install(manifest, directory: directory, plugin: nil, problems: problems)
    }

    /// Installs a plugin that runs inside the app.
    @discardableResult
    public func register(_ plugin: any StarkPlugin) -> Bool {
        var problems = plugin.manifest.structuralProblems
        if plugin.manifest.run != nil { problems.append("an in-process plugin has no run section") }
        return install(plugin.manifest, directory: nil, plugin: plugin, problems: problems)
    }

    private func install(_ manifest: PluginManifest, directory: URL?, plugin: (any StarkPlugin)?, problems structural: [String]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var problems = structural
        if problems.isEmpty {
            let taken = Set(pluginIDs).union(commands.keys)
            let proposed = [manifest.id] + manifest.commands.map { manifest.fullID(of: $0) }
            for name in proposed where taken.contains(name) { problems.append("\(name) is already used by another plugin") }
            for name in [manifest.id] + manifest.commands.map(\.id) + proposed where reserved.contains(name.lowercased()) {
                problems.append("\(name) is a built-in command or gesture name")
            }
            var proposedPhrases = Set<String>()
            for command in manifest.commands {
                for phrase in (command.phrases ?? []).map(VoicePhrase.normalized) {
                    if phrases[phrase] != nil || !proposedPhrases.insert(phrase).inserted { problems.append("the phrase \"\(phrase)\" is already taken") }
                }
            }
        }
        guard problems.isEmpty else {
            rejected.append(PluginRejection(source: manifest.id, problems: Array(Set(problems)).sorted())); return false
        }
        pluginIDs.append(manifest.id)
        for spec in manifest.commands {
            let id = manifest.fullID(of: spec)
            commands[id] = RegisteredCommand(id: id, pluginID: manifest.id, spec: spec, manifest: manifest, directory: directory, inProcess: plugin)
            order.append(id)
            for phrase in (spec.phrases ?? []).map(VoicePhrase.normalized) { phrases[phrase] = id }
        }
        return true
    }

    private func reject(_ source: String, _ problems: [String]) {
        lock.lock(); rejected.append(PluginRejection(source: source, problems: problems)); lock.unlock()
    }

    /// The installed commands of one plugin, in manifest order.
    public func commands(ofPlugin id: String) -> [RegisteredCommand] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { commands[$0] }.filter { $0.pluginID == id }
    }

    public func command(_ id: String) -> RegisteredCommand? { lock.lock(); defer { lock.unlock() }; return commands[id] }

    /// The permissions `id` declares that the user has not allowed, sorted. Empty means it may run.
    public func missingPermissions(for id: String) -> [PluginPermission] {
        lock.lock(); defer { lock.unlock() }
        guard let command = commands[id] else { return [] }
        return command.permissions.subtracting(granted.permissions(for: command.pluginID)).sorted()
    }

    /// The commands whose declared permissions are all allowed, in install order.
    public var enabledCommands: [RegisteredCommand] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { commands[$0] }.filter { $0.permissions.isSubset(of: granted.permissions(for: $0.pluginID)) }
    }

    /// The radial menu wedges for the enabled commands, at most `maximumRadialItems`.
    public var radialItems: [RadialMenuItem] {
        enabledCommands.prefix(Self.maximumRadialItems).map {
            RadialMenuItem(id: $0.id, title: $0.spec.title, symbol: $0.spec.symbol, action: .plugin($0.id))
        }
    }

    /// Voice phrases for the enabled commands, for the Phase 3 voice grammar to register.
    public var voicePhrases: [VoicePhrase] {
        let enabled = Set(enabledCommands.map(\.id))
        lock.lock(); defer { lock.unlock() }
        return phrases.filter { enabled.contains($0.value) }.map { VoicePhrase(phrase: $0.key, commandID: $0.value) }.sorted { $0.phrase < $1.phrase }
    }
}
