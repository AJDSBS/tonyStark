import XCTest
import StarkSimulation

final class StarkSmokeTests: XCTestCase {
    func testSuiteRuns() { XCTAssertEqual(StarkBench.main(arguments: []), 0) }
}
