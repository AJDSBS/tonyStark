import XCTest
import Gestures
import HologramSimulation
import Intent
import Plugins

final class RegistryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = PluginFixtures.scratchFolder() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ manifest: PluginManifest, named name: String? = nil) throws -> URL {
        let directory = folder.appendingPathComponent(name ?? manifest.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("plugin.json"))
        let script = directory.appendingPathComponent("run.sh")
        try "#!/bin/sh\nexit 0\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return directory
    }

    private func manifest(_ id: String, commands: [PluginCommandSpec] = [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt", permissions: [.notify])]) -> PluginManifest {
        PluginManifest(id: id, name: id, version: "1.0.0", run: PluginLaunch(executable: "run.sh"), commands: commands)
    }

    func testDiscoveryInstallsValidPluginsAndCollectsTheRest() throws {
        _ = try write(manifest("com.example.a"))
        _ = try write(manifest("com.example.b"))
        let broken = folder.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{ nope".utf8).write(to: broken.appendingPathComponent("plugin.json"))
        let registry = PluginRegistry(grants: PluginGrants(allowed: ["com.example.a": [.notify], "com.example.b": [.notify]]))
        XCTAssertEqual(registry.discover(in: folder), ["com.example.a", "com.example.b"])
        XCTAssertEqual(registry.rejections.map(\.source), ["broken"])
        XCTAssertEqual(registry.radialItems.map(\.id), ["com.example.a.go", "com.example.b.go"])
        XCTAssertEqual(registry.radialItems[0].action, .plugin("com.example.a.go"))
    }

    func testIdsThatCollideWithBuiltInsOrTheGrammarAreRejected() throws {
        let registry = PluginRegistry()
        var asCommand = 0, asPlugin = 0
        for name in ReservedNames.all().sorted() {
            let command = PluginManifest(id: "com.example.collide", name: "x", version: "1.0", run: PluginLaunch(executable: "run.sh"), commands: [PluginCommandSpec(id: name, title: "Go", symbol: "bolt")])
            if command.structuralProblems.isEmpty {
                XCTAssertFalse(registry.register(command, directory: try write(command, named: "command-\(name)")), "command named \(name)")
                asCommand += 1
            }
            let plugin = PluginManifest(id: name, name: "x", version: "1.0", run: PluginLaunch(executable: "run.sh"), commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt")])
            if plugin.structuralProblems.isEmpty {
                XCTAssertFalse(registry.register(plugin, directory: try write(plugin, named: "plugin-\(name)")), "plugin named \(name)")
                asPlugin += 1
            }
        }
        XCTAssertGreaterThan(asCommand, 20)
        XCTAssertGreaterThan(asPlugin, 0, "dotted built-in names such as switchspace.right")
        XCTAssertTrue(registry.rejections.allSatisfy { $0.problems.contains { $0.contains("built-in command or gesture name") } })
    }

    func testPluginsCannotShareIdsCommandsOrPhrases() throws {
        let registry = PluginRegistry(grants: PluginGrants(allowed: ["com.example.a": [.notify]]))
        XCTAssertTrue(registry.register(manifest("com.example.a", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt", phrases: ["do the thing"], permissions: [.notify])]), directory: try write(manifest("com.example.a"))))
        XCTAssertFalse(registry.register(manifest("com.example.a"), directory: try write(manifest("com.example.a"))), "same plugin id")
        let overlapping = manifest("com.example", commands: [PluginCommandSpec(id: "a-go", title: "x", symbol: "bolt")])
        XCTAssertTrue(registry.register(overlapping, directory: try write(overlapping)), "com.example.a-go is not com.example.a.go")
        let shadow = manifest("com.example.a.go", commands: [PluginCommandSpec(id: "x", title: "x", symbol: "bolt")])
        XCTAssertFalse(registry.register(shadow, directory: try write(shadow)), "a plugin id equal to another's command id")
        let phrase = manifest("com.example.b", commands: [PluginCommandSpec(id: "go", title: "Go", symbol: "bolt", phrases: ["Do the thing!"])])
        XCTAssertFalse(registry.register(phrase, directory: try write(phrase)), "same spoken phrase, however written")
    }

    func testExecutablesThatEscapeTheFolderAreRejected() throws {
        let registry = PluginRegistry()
        let escaping = manifest("com.example.escape")
        let directory = try write(escaping)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("run.sh"))
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("run.sh"), withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        XCTAssertFalse(registry.register(escaping, directory: directory))
        XCTAssertTrue(registry.rejections[0].problems.contains { $0.contains("outside the plugin folder") })
        let missing = manifest("com.example.missing")
        XCTAssertFalse(registry.register(missing, directory: folder.appendingPathComponent("nowhere")))
    }

    func testCommandsWithoutTheirPermissionsStayOutOfTheMenuUntilAllowed() throws {
        let registry = PluginRegistry()
        let notes = manifest("com.example.notes")
        XCTAssertTrue(registry.register(notes, directory: try write(notes)))
        XCTAssertEqual(registry.radialItems, [])
        XCTAssertEqual(registry.missingPermissions(for: "com.example.notes.go"), [.notify])
        registry.grants = PluginGrants(allowed: ["com.example.notes": [.notify]])
        XCTAssertEqual(registry.radialItems.count, 1)
        registry.grants = PluginGrants()
        XCTAssertEqual(registry.radialItems, [], "taking the grant back removes the wedge")
    }

    func testTheMenuTakesAtMostSixPluginWedgesAndVoiceFollowsEnabledCommands() throws {
        let registry = PluginRegistry(grants: PluginGrants(allowed: ["com.example.many": [.notify]]))
        let many = manifest("com.example.many", commands: (0..<8).map { PluginCommandSpec(id: "c\($0)", title: "C\($0)", symbol: "bolt", phrases: ["do c\($0)"], permissions: [.notify]) })
        XCTAssertTrue(registry.register(many, directory: try write(many)))
        XCTAssertEqual(registry.radialItems.count, PluginRegistry.maximumRadialItems)
        XCTAssertEqual(registry.voicePhrases.count, 8)
        XCTAssertEqual(registry.voicePhrases.first, VoicePhrase(phrase: "do c0", commandID: "com.example.many.c0"))
        registry.grants = PluginGrants()
        XCTAssertEqual(registry.voicePhrases, [])
    }

    func testRadialItemsFitTheEnginesMenuWithTheBuiltIns() {
        XCTAssertLessThanOrEqual(RadialMenuItem.defaults.count + PluginRegistry.maximumRadialItems, 12)
    }
}
