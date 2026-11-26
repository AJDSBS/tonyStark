import XCTest
import HologramSimulation
import Intent
import Plugins

final class ExamplesTests: XCTestCase {
    private var examples: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/Plugins")
    }

    func testTheShippedExamplesInstallAndRunWithTheirPermissions() throws {
        let registry = PluginRegistry()
        XCTAssertEqual(registry.discover(in: examples).sorted(), ["com.example.docs", "com.example.hello", "com.example.timestamp"])
        XCTAssertEqual(registry.rejections, [])

        var grants = PluginGrants()
        for id in registry.installedPluginIDs { grants.allowed[id] = Set(registry.commands(ofPlugin: id).flatMap { $0.permissions }) }
        registry.grants = grants
        let effects = RecordingEffects()
        let host = PluginHost(registry: registry, effects: effects)

        let hello = host.execute("com.example.hello.greet", argument: nil)
        XCTAssertNil(hello.failure); XCTAssertEqual(hello.message, "Hello from a plugin"); XCTAssertEqual(hello.applied.map(\.type), ["notify"])
        let docs = host.execute("com.example.docs.open", argument: nil)
        XCTAssertNil(docs.failure); XCTAssertEqual(docs.applied.map(\.type), ["openURL"])
        let stamp = host.execute("com.example.timestamp.copy", argument: nil)
        XCTAssertNil(stamp.failure); XCTAssertEqual(stamp.applied.map(\.type), ["clipboard", "notify"])
    }

    func testWithoutAGrantTheExamplesDoNothing() {
        let registry = PluginRegistry()
        registry.discover(in: examples)
        let host = PluginHost(registry: registry, effects: RecordingEffects())
        XCTAssertEqual(host.execute("com.example.hello.greet", argument: nil).failure, .needsPermission([.notify]))
    }
}
