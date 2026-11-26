import XCTest
import HologramSimulation

final class HologramSmokeTests: XCTestCase {
    func testSuiteRuns() { XCTAssertEqual(HologramBench.main(arguments: []), 0) }
}
