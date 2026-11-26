import XCTest
@testable import Diagnostics

final class CrashRecordTests: XCTestCase {
    private func record(_ lines: [String]) -> Data { Data((["TSCRASH 1"] + lines).joined(separator: "\n").utf8) }

    func testASignalRecordBecomesOffsetsIntoTheMainExecutable() throws {
        let data = record(["kind=signal", "signal=11", "time=1790000000", "base=0x100000000", "end=0x100200000", "version=0.1.0", "build=7",
                           "revision=abcdef1", "frame=0x100001234", "frame=0x7ff800001234", "frame=0x1001fffff"])
        let summary = try XCTUnwrap(CrashRecordParser.parse(data))
        XCTAssertEqual(summary.kind, .signal)
        XCTAssertEqual(summary.signal, "SIGSEGV")
        XCTAssertEqual(summary.occurredAt, Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertEqual(summary.frames, [.init(module: "main", offset: 0x1234), .init(module: "other", offset: nil), .init(module: "main", offset: 0x1fffff)])
        XCTAssertEqual(summary.appVersion, "0.1.0")
        XCTAssertEqual(summary.revision, "abcdef1")
    }

    func testAnExceptionKeepsItsNameButNeverItsReason() throws {
        let data = record(["kind=exception", "time=1790000000", "exception=NSInvalidArgumentException",
                           "reason=-[NSURL initWithString:]: nil string for /Users/alice/Secret/plan.key"])
        let summary = try XCTUnwrap(CrashRecordParser.parse(data))
        XCTAssertEqual(summary.exceptionName, "NSInvalidArgumentException")
        let encoded = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        XCTAssertFalse(encoded.contains("alice"))
        XCTAssertFalse(encoded.contains("reason"))
    }

    func testUnsafeValuesAreDroppedAndUnknownKeysIgnored() throws {
        let data = record(["kind=signal", "time=1790000000", "exception=/Users/alice/x", "version=../..", "build=1; rm", "signal=99",
                           "window=Bank statement – Safari", "frame=0xZZ", "frame=notanaddress", "frame=0x"])
        let summary = try XCTUnwrap(CrashRecordParser.parse(data))
        XCTAssertNil(summary.exceptionName)
        XCTAssertNil(summary.appVersion)
        XCTAssertNil(summary.appBuild)
        XCTAssertNil(summary.signal)
        XCTAssertTrue(summary.frames.isEmpty)
    }

    func testMalformedOrOversizedRecordsAreRejected() {
        XCTAssertNil(CrashRecordParser.parse(Data()))
        XCTAssertNil(CrashRecordParser.parse(Data("TSCRASH 2\nkind=signal\ntime=1790000000".utf8)))
        XCTAssertNil(CrashRecordParser.parse(record(["kind=signal"])), "no time")
        XCTAssertNil(CrashRecordParser.parse(record(["kind=signal", "time=12"])), "implausible time")
        XCTAssertNil(CrashRecordParser.parse(record(["kind=banana", "time=1790000000"])))
        XCTAssertNil(CrashRecordParser.parse(Data([0xFF, 0xFE, 0x00, 0x01])))
        XCTAssertNil(CrashRecordParser.parse(record(["kind=signal", "time=1790000000", String(repeating: "x", count: CrashRecordParser.maximumBytes)])))
    }

    func testFrameCountIsCapped() throws {
        let frames = (0..<500).map { "frame=0x\(String(0x100000000 + $0 * 16, radix: 16))" }
        let summary = try XCTUnwrap(CrashRecordParser.parse(record(["kind=signal", "time=1790000000"] + frames)))
        XCTAssertEqual(summary.frames.count, CrashRecordParser.maximumFrames)
    }

    func testStoreRenamesThePendingFileKeepsTheNewestAndDeletesOnRequest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crash-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CrashReportStore(directory: dir)
        for index in 0..<12 {
            try record(["kind=signal", "signal=6", "time=\(1_790_000_000 + index)"]).write(to: store.pendingFile)
            store.adoptPending()
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.pendingFile.path))
        }
        let reports = store.reports()
        XCTAssertEqual(reports.count, CrashReportStore.maximumReports)
        XCTAssertEqual(reports.first?.occurredAt, Date(timeIntervalSince1970: 1_790_000_011), "newest first")
        try Data("garbage".utf8).write(to: store.pendingFile)
        store.adoptPending()
        XCTAssertEqual(store.reports().count, CrashReportStore.maximumReports, "an unreadable record is discarded, not kept")
        store.deleteAll()
        XCTAssertTrue(store.reports().isEmpty)
    }
}
