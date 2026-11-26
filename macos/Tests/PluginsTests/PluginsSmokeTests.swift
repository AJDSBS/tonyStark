import XCTest
import Plugins

final class PluginsSmokeTests: XCTestCase {
    func testModuleLoads() { _ = Plugins.self }
}
