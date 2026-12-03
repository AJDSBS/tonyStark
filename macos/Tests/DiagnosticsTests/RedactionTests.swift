import XCTest
@testable import Diagnostics

final class RedactionTests: XCTestCase {
    private let hostile = [
        "/Users/alice/Documents/Tax Return 2025.pdf", "Quarterly plan – Safari", "NSInvalidArgumentException\nSecret transcript: open my bank",
        "alice@example.com", "https://evil.example/upload?token=abc", "../../etc/passwd", "ＮＳＩnvalid", "Nаme", "a b", "", " ",
        "NSException;rm -rf ~", "<script>alert(1)</script>", String(repeating: "A", count: 5000), "name\u{0}", "tab\tname", "ünïcode"
    ]

    func testIdentifierAcceptsOnlyShortAsciiNames() {
        XCTAssertEqual(Redactor.identifier("NSInvalidArgumentException"), "NSInvalidArgumentException")
        XCTAssertEqual(Redactor.identifier("tech.studyd.tonystark.gestures"), "tech.studyd.tonystark.gestures")
        for text in hostile { XCTAssertNil(Redactor.identifier(text), "accepted: \(text.prefix(40))") }
        XCTAssertNil(Redactor.identifier("1Starts"))
        XCTAssertNil(Redactor.identifier(nil))
    }

    func testVersionRevisionAndModelPatterns() {
        for good in ["14", "14.5", "0.1.0", "1.2.3.4"] { XCTAssertEqual(Redactor.version(good), good) }
        for bad in ["", "1.", ".1", "1..2", "1.2.3.4.5", "v1.0", "1.0-beta", "1234567890.1", "1.0 ", "١٤"] + hostile {
            XCTAssertNil(Redactor.version(bad), bad)
        }
        XCTAssertEqual(Redactor.revision("a1b2c3d"), "a1b2c3d")
        for bad in ["a1b2c3", "A1B2C3D", "g1b2c3d", "a1b2c3d/etc"] { XCTAssertNil(Redactor.revision(bad), bad) }
        XCTAssertEqual(Redactor.hardwareModel("Mac14,2"), "Mac14,2")
        XCTAssertEqual(Redactor.hardwareModel("MacBookPro18,3"), "MacBookPro18,3")
        for bad in ["Alices-MacBook-Pro", "Mac14", "Mac14,2,3", "Mac,", "Mac14,2 "] { XCTAssertNil(Redactor.hardwareModel(bad), bad) }
        XCTAssertNil(Redactor.architecture("arm64e; uname -a"))
    }

    func testMachineSpecificLiteralsUseTheKernelHostName() {
        XCTAssertFalse(Redactor.hostName.isEmpty)
        XCTAssertTrue(Redactor.machineSpecificLiterals.contains(NSUserName()))
    }

    func testScrubRemovesMachineLiteralsAnywhereIgnoringCase() {
        let scrubbed = Redactor.scrub("path /Users/Alice/x and ALICE and host alices-mbp", removing: ["alice", "alices-mbp", "ab"])
        XCTAssertFalse(scrubbed.lowercased().contains("alice"))
        XCTAssertEqual(Redactor.scrub("keep ab", removing: ["ab"]), "keep ab", "too short to be a meaningful literal")
    }
}
