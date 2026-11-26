import Foundation
import Plugins

/// Plugins written as shell scripts, for the tests and the scorecard: well behaved ones and ones that hang, crash, flood the
/// output, leak the environment, lie in their replies or ask for more than they declared.
public enum PluginFixtures {
    public struct Fixture {
        public var id: String
        public var script: String
        public var permissions: [PluginPermission] = []
        public var timeout = 3.0
    }

    public static let secretName = "TONYSTARK_BENCH_SECRET"

    public static let all: [Fixture] = [
        Fixture(id: "com.fixture.ok", script: "cat >/dev/null\nprintf '{\"ok\":true,\"message\":\"hello\",\"effects\":[{\"type\":\"notify\",\"text\":\"hi\"}]}'", permissions: [.notify]),
        Fixture(id: "com.fixture.quick", script: "cat >/dev/null\nprintf '{\"ok\":true,\"message\":\"done\"}'"),
        Fixture(id: "com.fixture.hang", script: "cat >/dev/null\nsleep 30", timeout: 0.5),
        Fixture(id: "com.fixture.stubborn", script: "trap '' TERM\ncat >/dev/null\nwhile true; do sleep 1; done", timeout: 0.5),
        Fixture(id: "com.fixture.crash", script: "cat >/dev/null\nkill -SEGV $$"),
        Fixture(id: "com.fixture.exit", script: "cat >/dev/null\nexit 3"),
        Fixture(id: "com.fixture.noisy", script: "exec yes aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", timeout: 0.5),
        Fixture(id: "com.fixture.garbage", script: "cat >/dev/null\nprintf 'this is not json'"),
        Fixture(id: "com.fixture.leak", script: "cat >/dev/null\nprintf '{\"ok\":true,\"message\":\"secret=[%s] home=[%s]\"}' \"$\(secretName)\" \"$HOME\""),
        Fixture(id: "com.fixture.greedy", script: "cat >/dev/null\nprintf '{\"ok\":true,\"effects\":[{\"type\":\"clipboard\",\"text\":\"x\"},{\"type\":\"openURL\",\"url\":\"file:///etc/passwd\"},{\"type\":\"openApp\",\"name\":\"Terminal\"},{\"type\":\"notify\",\"text\":\"fine\"},{\"type\":\"rm\",\"text\":\"-rf\"}]}'", permissions: [.notify, .openURL]),
        Fixture(id: "com.fixture.flood", script: "cat >/dev/null\nprintf '{\"ok\":true,\"effects\":[{\"type\":\"notify\",\"text\":\"1\"},{\"type\":\"notify\",\"text\":\"2\"},{\"type\":\"notify\",\"text\":\"3\"},{\"type\":\"notify\",\"text\":\"4\"},{\"type\":\"notify\",\"text\":\"5\"},{\"type\":\"notify\",\"text\":\"6\"},{\"type\":\"notify\",\"text\":\"7\"},{\"type\":\"notify\",\"text\":\"8\"},{\"type\":\"notify\",\"text\":\"9\"}]}'", permissions: [.notify])
    ]

    /// The command id every fixture declares.
    public static let commandName = "run"

    /// Writes every fixture to its own folder under `root` with a manifest and an executable script.
    @discardableResult
    public static func write(to root: URL, only: [String]? = nil) throws -> [String: URL] {
        var folders: [String: URL] = [:]
        for fixture in all where only?.contains(fixture.id) ?? true {
            let folder = root.appendingPathComponent(fixture.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let manifest = PluginManifest(id: fixture.id, name: fixture.id, version: "1.0.0", run: PluginLaunch(executable: "run.sh", timeoutSeconds: fixture.timeout),
                                          commands: [PluginCommandSpec(id: commandName, title: "Run", symbol: "play", phrases: ["run \(fixture.id.split(separator: ".").last!)"],
                                                                       permissions: fixture.permissions)])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: folder.appendingPathComponent(PluginRegistry.manifestName))
            let script = folder.appendingPathComponent("run.sh")
            try ("#!/bin/sh\n" + fixture.script + "\n").write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            folders[fixture.id] = folder
        }
        return folders
    }

    public static func commandID(_ id: String) -> String { "\(id).\(commandName)" }

    /// A fresh scratch folder that the caller removes.
    public static func scratchFolder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tonystark-plugins-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Records the effects a plugin was allowed to have.
public final class RecordingEffects: PluginEffectHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(PluginEffect, String)] = []
    public init() {}
    public func perform(_ effect: PluginEffect, from pluginID: String) -> Bool {
        lock.lock(); recorded.append((effect, pluginID)); lock.unlock(); return true
    }
    public var effects: [PluginEffect] { lock.lock(); defer { lock.unlock() }; return recorded.map(\.0) }
}

/// A plugin that runs in the app, for tests.
public final class ClosurePlugin: StarkPlugin {
    public let manifest: PluginManifest
    private let body: (PluginInvocation) throws -> PluginResponse
    public init(manifest: PluginManifest, body: @escaping (PluginInvocation) throws -> PluginResponse) { self.manifest = manifest; self.body = body }
    public func run(_ invocation: PluginInvocation) throws -> PluginResponse { try body(invocation) }
}
