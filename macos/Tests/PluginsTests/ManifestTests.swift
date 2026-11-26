import XCTest
import Plugins

final class ManifestTests: XCTestCase {
    private func manifest(id: String = "com.example.notes", executable: String = "run.sh", commands: [PluginCommandSpec]? = nil) -> PluginManifest {
        PluginManifest(id: id, name: "Notes", version: "1.0.0", run: PluginLaunch(executable: executable),
                       commands: commands ?? [PluginCommandSpec(id: "new-note", title: "New Note", symbol: "note.text", phrases: ["new note"], permissions: [.notify])])
    }

    func testAValidManifestHasNoProblems() {
        XCTAssertEqual(manifest().structuralProblems, [])
    }

    func testMalformedIdsAreRejected() {
        for id in ["notes", "Com.Example", "com..example", "com.example.", "-com.example", "com.exa mple", "com.example/../x", ""] {
            XCTAssertFalse(manifest(id: id).structuralProblems.isEmpty, "\"\(id)\"")
        }
    }

    func testExecutablesMustStayInsideThePluginFolder() {
        for path in ["/bin/sh", "../run.sh", "bin/../../run.sh", "~/run.sh", ""] {
            XCTAssertFalse(manifest(executable: path).structuralProblems.isEmpty, path)
        }
        XCTAssertEqual(manifest(executable: "bin/run.sh").structuralProblems, [])
    }

    func testCommandsAreChecked() {
        let ok = PluginCommandSpec(id: "a", title: "A", symbol: "star")
        XCTAssertFalse(manifest(commands: []).structuralProblems.isEmpty)
        XCTAssertFalse(manifest(commands: [ok, ok]).structuralProblems.isEmpty, "duplicate id")
        XCTAssertFalse(manifest(commands: [PluginCommandSpec(id: "A", title: "A", symbol: "star")]).structuralProblems.isEmpty)
        XCTAssertFalse(manifest(commands: [PluginCommandSpec(id: "a", title: "", symbol: "star")]).structuralProblems.isEmpty)
        XCTAssertFalse(manifest(commands: [PluginCommandSpec(id: "a", title: "A", symbol: "star; rm")]).structuralProblems.isEmpty)
        XCTAssertFalse(manifest(commands: [PluginCommandSpec(id: "a", title: "A", symbol: "star", phrases: ["!!!"])]).structuralProblems.isEmpty)
        XCTAssertFalse(manifest(commands: (0..<9).map { PluginCommandSpec(id: "c\($0)", title: "C", symbol: "star") }).structuralProblems.isEmpty)
    }

    func testAnUnknownPermissionDoesNotDecode() throws {
        let json = #"{"id":"com.example.x","name":"X","version":"1.0","commands":[{"id":"a","title":"A","symbol":"star","permissions":["root"]}]}"#
        XCTAssertThrowsError(try JSONDecoder().decode(PluginManifest.self, from: Data(json.utf8)))
    }

    func testManifestRoundTripsThroughJSON() throws {
        let original = manifest()
        XCTAssertEqual(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(original)), original)
        XCTAssertEqual(original.fullID(of: original.commands[0]), "com.example.notes.new-note")
    }

    func testTimeoutsAreClamped() {
        XCTAssertEqual(PluginLaunch(executable: "x").timeout, 5)
        XCTAssertEqual(PluginLaunch(executable: "x", timeoutSeconds: 1000).timeout, 30)
        XCTAssertEqual(PluginLaunch(executable: "x", timeoutSeconds: 0).timeout, 0.1)
    }

    func testEffectsAreValidatedByContent() {
        XCTAssertTrue(PluginEffect(type: "notify", text: "hi").isWellFormed)
        XCTAssertFalse(PluginEffect(type: "notify", text: "").isWellFormed)
        XCTAssertTrue(PluginEffect(type: "openURL", url: "https://example.com/a").isWellFormed)
        for url in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:", "https://", "not a url"] {
            XCTAssertFalse(PluginEffect(type: "openURL", url: url).isWellFormed, url)
        }
        XCTAssertFalse(PluginEffect(type: "openApp", name: "/Applications/Evil.app").isWellFormed)
        XCTAssertFalse(PluginEffect(type: "format-disk").isWellFormed)
        XCTAssertNil(PluginEffect(type: "format-disk").permission)
    }
}
