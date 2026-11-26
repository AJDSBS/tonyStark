import XCTest
@testable import Diagnostics

final class DiagnosticsReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func latency() -> LatencySnapshot {
        LatencySnapshot(fps: 58.5, frames: 585, inference: Percentiles(p50: 0.008, p95: 0.012), gesture: Percentiles(p50: 0.0001, p95: 0.0003),
                        queueing: Percentiles(p50: 0.0004, p95: 0.001), motionToAction: Percentiles(p50: 0.021, p95: 0.034), actionSamples: 40)
    }

    func testFieldsThatFailTheirPatternAreDroppedNotPassedThrough() {
        let secret = "/Users/alice/Documents/Quarterly plan.key – Keynote"
        let input = DiagnosticsInput(appVersion: secret, appBuild: "1", appRevision: secret, osVersion: "Alice's MacBook", architecture: secret,
                                     hardwareModel: secret, displays: 2, cameras: 1, trackerBackend: .cpu, updateChannel: secret)
        let report = DiagnosticsReportBuilder.build(input, at: now)
        XCTAssertNil(report.app.version)
        XCTAssertNil(report.app.revision)
        XCTAssertNil(report.system.osVersion)
        XCTAssertNil(report.system.architecture)
        XCTAssertNil(report.system.hardwareModel)
        XCTAssertNil(report.setup.updateChannel)
        XCTAssertEqual(report.app.build, "1")
        let text = String(decoding: DiagnosticsReportBuilder.render(report, scrubbing: ["alice"]), as: UTF8.self)
        for fragment in ["Users", "alice", "Alice", "Quarterly", "Keynote", "Documents", "/"] where fragment != "/" {
            XCTAssertFalse(text.contains(fragment), fragment)
        }
    }

    func testSensitiveLiteralsAreScrubbedFromTheFinishedReportEvenWhenAFieldWouldAllowThem() {
        let input = DiagnosticsInput(appVersion: "1.0", hardwareModel: "Mac14,2")
        let text = String(decoding: DiagnosticsReportBuilder.render(DiagnosticsReportBuilder.build(input, at: now), scrubbing: ["Mac14"]), as: UTF8.self)
        XCTAssertFalse(text.contains("Mac14"))
        XCTAssertTrue(text.contains(Redactor.placeholder))
    }

    func testTimingIsReportedAsMillisecondNumbers() {
        let report = DiagnosticsReportBuilder.build(DiagnosticsInput(latency: latency()), at: now)
        let timing = try! XCTUnwrap(report.timing)
        XCTAssertEqual(timing.motionToActionP50Ms ?? 0, 21, accuracy: 1e-9)
        XCTAssertEqual(timing.motionToActionP95Ms ?? 0, 34, accuracy: 1e-9)
        XCTAssertEqual(timing.inferenceP95Ms ?? 0, 12, accuracy: 1e-9)
        XCTAssertNil(DiagnosticsReportBuilder.build(DiagnosticsInput(latency: LatencySnapshot(fps: 0, frames: 0, inference: nil, gesture: nil, queueing: nil, motionToAction: nil, actionSamples: 0)), at: now).timing)
    }

    func testCountsAreClamped() {
        let report = DiagnosticsReportBuilder.build(DiagnosticsInput(displays: 100_000, cameras: -3), at: now)
        XCTAssertEqual(report.setup.displays, 64)
        XCTAssertEqual(report.setup.cameras, 0)
    }

    func testTheReportHasNoFieldForTheDataThePrivacyPolicyExcludes() {
        let report = DiagnosticsReportBuilder.build(DiagnosticsInput(appVersion: "1.0", displays: 1, cameras: 1, trackerBackend: .gpu, latency: latency()), at: now)
        let json = String(decoding: DiagnosticsReportBuilder.render(report, scrubbing: []), as: UTF8.self).lowercased()
        for word in ["frame\"", "image", "audio", "landmark", "transcript", "window", "title", "path", "user", "voice", "face", "hand\""] {
            XCTAssertFalse(json.contains(word), "report mentions \(word)")
        }
    }

    func testRenderIsDeterministicSoPreviewAndUploadAreTheSameBytes() {
        let report = DiagnosticsReportBuilder.build(DiagnosticsInput(appVersion: "1.0", latency: latency()), at: now)
        XCTAssertEqual(DiagnosticsReportBuilder.render(report, scrubbing: []), DiagnosticsReportBuilder.render(report, scrubbing: []))
        let decoded = try! { () -> DiagnosticsReport in
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(DiagnosticsReport.self, from: DiagnosticsReportBuilder.render(report, scrubbing: []))
        }()
        XCTAssertEqual(decoded, report)
    }

    func testTimingHistoryComesFromTheLogAsNumbersOnly() {
        let log = """
        2026-11-26T12:00:05Z 59.8 fps · motion→action p50/p95 12.3/20.1 ms (n=5) · inference 8.0/9.5 · queue 0.5/1.0 · gesture 0.1/0.2
        2026-11-26T12:00:10Z 30.0 fps · motion→action p50/p95 – ms (n=0) · inference 8.0/9.5 · queue – · gesture 0.1/0.2
        2026-11-26T12:00:15Z 59.8 fps · motion→action p50/p95 /Users/alice/secret ms (n=5) · inference 8.0/9.5 · queue 0.5/1.0 · gesture 0.1/0.2
        2026-11-26T12:00:20Z opened /Users/alice/Documents/plan.key
        not a timing line at all
        """
        let entries = TimingLogParser.parse(log)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].motionToActionP95Ms, 20.1)
        XCTAssertEqual(entries[0].actionSamples, 5)
        XCTAssertNil(entries[1].motionToActionP50Ms)
        XCTAssertNil(entries[1].queueP50Ms)
        XCTAssertEqual(entries[1].gestureP95Ms, 0.2)
    }

    func testTimingHistoryKeepsTheNewestLines() {
        let lines = (0..<100).map { "2026-11-26T12:\(String(format: "%02d", $0 / 60)):\(String(format: "%02d", $0 % 60))Z 60.0 fps · motion→action p50/p95 \($0).0/\($0).5 ms (n=1) · inference 1.0/2.0 · queue 1.0/2.0 · gesture 1.0/2.0" }
        let entries = TimingLogParser.parse(lines.joined(separator: "\n"))
        XCTAssertEqual(entries.count, 60)
        XCTAssertEqual(entries.last?.motionToActionP50Ms, 99)
    }
}
