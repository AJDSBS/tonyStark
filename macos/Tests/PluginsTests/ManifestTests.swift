import XCTest
import Plugins

final class ManifestTests: XCTestCase {
    func testValidManifestHasNoProblems() {
        let manifest = PluginManifest(id: "com.example.notes", name: "Notes", version: "1.0.0", run: PluginLaunch(executable: "run.sh"),
                                      commands: [PluginCommandSpec(id: "new-note", title: "New Note", symbol: "note.text")])
        XCTAssertEqual(manifest.structuralProblems, [])
    }
}
