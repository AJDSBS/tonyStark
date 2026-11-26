import XCTest
import HologramSimulation
import Simulation

/// The gate CI enforces with `tonystark-bench --suite hologram`, on one seed in a debug build. Limits on measured time are left to
/// the release run in CI, because a debug build is not what the limits describe.
final class HologramScorecardTests: XCTestCase {
    private let benchmarks = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Benchmarks")

    private static let sharedCard = HologramBench.run(seeds: 1)

    private func isTimed(_ key: String) -> Bool { key.contains("_us_") || key.contains("latency") || key.contains("_ms_") && key.hasPrefix("stress") }

    func testEveryMetricIsMeasured() {
        for metric in HologramMetrics.all { XCTAssertNotNil(Self.sharedCard.metrics[metric.key], metric.key) }
    }

    func testTheCommittedThresholdsNameOnlyMeasuredMetrics() throws {
        let thresholds = try Thresholds(contentsOf: benchmarks.appendingPathComponent("thresholds-hologram.json"))
        for key in thresholds.metrics.keys { XCTAssertNotNil(Self.sharedCard.metrics[key], key) }
    }

    func testTheScorecardStaysInsideTheLimitsThatDoNotDependOnTheBuild() throws {
        var thresholds = try Thresholds(contentsOf: benchmarks.appendingPathComponent("thresholds-hologram.json"))
        thresholds.metrics = thresholds.metrics.filter { !isTimed($0.key) }
        XCTAssertEqual(Self.sharedCard.violations(thresholds), [])
        XCTAssertEqual(Self.sharedCard.failures, [])
    }

    func testTheReportListsEveryTable() {
        let report = Self.sharedCard.markdown()
        for title in ["Visual angle error by element", "Frame-cost model", "Cues", "Hostile plugins", "Manifest validation", "Stress stream"] {
            XCTAssertTrue(report.contains(title), title)
        }
    }

    func testMainWritesTheCardAndHonoursTheThresholds() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("hologram-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let impossible = out.appendingPathComponent("impossible.json")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data(#"{"metrics":{"radial_hit_agreement":{"min":2}}}"#.utf8).write(to: impossible)
        XCTAssertEqual(HologramBench.main(arguments: ["--seeds", "1", "--out", out.path, "--quiet", "--hologram-thresholds", impossible.path]), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("hologram.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("hologram.md").path))
        XCTAssertEqual(HologramBench.main(arguments: ["--out", out.path, "--hologram-thresholds", "/nonexistent.json"]), 2)
    }
}
