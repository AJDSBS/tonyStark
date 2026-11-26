import XCTest
@testable import Diagnostics

private final class RecordingSender: ReportSender {
    var sent: [(Data, URL)] = []
    var failure: Error?
    func send(_ body: Data, to url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        sent.append((body, url))
        completion(failure.map { .failure($0) } ?? .success(()))
    }
}

final class ReportingConsentTests: XCTestCase {
    private func outcome(_ body: Data, _ preferences: ReportingPreferences, _ sender: ReportSender) -> UploadOutcome {
        var result: UploadOutcome?
        DiagnosticsUploader.upload(body, preferences: preferences, sender: sender) { result = $0 }
        return result!
    }

    func testNothingIsSentByDefault() {
        let sender = RecordingSender()
        let preferences = ReportingPreferences(storage: MemoryConsentStorage())
        XCTAssertFalse(preferences.uploadAllowed)
        XCTAssertNil(preferences.endpoint)
        XCTAssertEqual(outcome(Data("x".utf8), preferences, sender), .notPermitted)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func testAnEndpointAloneIsNotConsent() throws {
        let sender = RecordingSender()
        let preferences = ReportingPreferences(storage: MemoryConsentStorage())
        try preferences.setEndpoint("https://reports.example.com/ingest")
        XCTAssertEqual(outcome(Data("x".utf8), preferences, sender), .notPermitted)
        XCTAssertTrue(sender.sent.isEmpty)
    }

    func testConsentIsRecordedWithATimestampAndTheExactBytesAreSent() throws {
        let sender = RecordingSender()
        let preferences = ReportingPreferences(storage: MemoryConsentStorage())
        try preferences.setEndpoint("https://reports.example.com/ingest")
        let when = Date(timeIntervalSince1970: 1_790_000_000)
        try preferences.grantConsent(at: when)
        XCTAssertEqual(preferences.consentedAt, when)
        let body = DiagnosticsReportBuilder.render(DiagnosticsReportBuilder.build(DiagnosticsInput(appVersion: "1.0"), at: when), scrubbing: [])
        XCTAssertEqual(outcome(body, preferences, sender), .sent)
        XCTAssertEqual(sender.sent.count, 1)
        XCTAssertEqual(sender.sent[0].0, body)
        XCTAssertEqual(sender.sent[0].1.absoluteString, "https://reports.example.com/ingest")
    }

    func testRevokingStopsUploadsAndIsRemembered() throws {
        let storage = MemoryConsentStorage()
        let preferences = ReportingPreferences(storage: storage)
        try preferences.setEndpoint("https://reports.example.com/ingest")
        try preferences.grantConsent()
        let when = Date(timeIntervalSince1970: 1_790_000_100)
        preferences.revoke(at: when)
        let sender = RecordingSender()
        XCTAssertEqual(outcome(Data("x".utf8), preferences, sender), .notPermitted)
        XCTAssertTrue(sender.sent.isEmpty)
        let reloaded = ReportingPreferences(storage: storage)
        XCTAssertFalse(reloaded.uploadAllowed)
        XCTAssertEqual(reloaded.revokedAt, when)
    }

    func testConsentSurvivesARestartButNotAChangeOfEndpoint() throws {
        let storage = MemoryConsentStorage()
        let first = ReportingPreferences(storage: storage)
        try first.setEndpoint("https://a.example.com/ingest")
        try first.grantConsent()
        XCTAssertTrue(ReportingPreferences(storage: storage).uploadAllowed)
        let second = ReportingPreferences(storage: storage)
        try second.setEndpoint("https://b.example.com/ingest")
        XCTAssertFalse(second.uploadAllowed, "consent was given for a different server")
        try second.setEndpoint("https://a.example.com/ingest")
        XCTAssertTrue(second.uploadAllowed)
        try second.setEndpoint(nil)
        XCTAssertFalse(second.uploadAllowed)
    }

    func testOnlyHttpsEndpointsWithoutCredentialsAreAccepted() {
        let preferences = ReportingPreferences(storage: MemoryConsentStorage())
        for bad in ["http://reports.example.com", "ftp://x.example.com", "https://", "https://user:pw@reports.example.com", "reports.example.com",
                    "file:///etc/passwd", "javascript:alert(1)", "https://" + String(repeating: "a", count: 3000) + ".com"] {
            XCTAssertThrowsError(try preferences.setEndpoint(bad), bad)
        }
        XCTAssertNil(preferences.endpoint)
        XCTAssertThrowsError(try preferences.grantConsent())
    }

    func testASenderFailureIsReportedWithoutLeakingTheMessage() throws {
        struct Boom: Error, CustomStringConvertible { var description: String { "/Users/alice/secret" } }
        let sender = RecordingSender()
        sender.failure = Boom()
        let preferences = ReportingPreferences(storage: MemoryConsentStorage())
        try preferences.setEndpoint("https://reports.example.com/ingest")
        try preferences.grantConsent()
        XCTAssertEqual(outcome(Data("x".utf8), preferences, sender), .failed("Boom"))
    }

    func testCorruptStoredStateMeansNoConsent() {
        let storage = MemoryConsentStorage()
        storage.save(Data("{\"consentedAt\": \"yesterday-ish\"}".utf8))
        XCTAssertFalse(ReportingPreferences(storage: storage).uploadAllowed)
    }
}
