import XCTest
@testable import Updates

final class UpdateConfigurationTests: XCTestCase {
    private let goodKey = Data((1...32).map(UInt8.init)).base64EncodedString()

    func testAnHttpsFeedAndA32ByteKeyAreReady() {
        let result = UpdateConfiguration.evaluate(feedURL: "https://example.com/appcast.xml", publicKey: goodKey)
        XCTAssertEqual(result, .ready(feed: URL(string: "https://example.com/appcast.xml")!))
    }

    func testEveryUnusableFeedIsRefused() {
        for feed in [nil, "", "  ", "http://example.com/appcast.xml", "ftp://example.com/a.xml", "https://", "not a url",
                     "https://user:secret@example.com/appcast.xml", "file:///tmp/appcast.xml", "https:///appcast.xml"] {
            XCTAssertFalse(UpdateConfiguration.evaluate(feedURL: feed, publicKey: goodKey).isReady, "\(feed ?? "nil")")
        }
    }

    func testEveryUnusableKeyIsRefused() {
        let thirtyOne = Data(repeating: 7, count: 31).base64EncodedString()
        let thirtyThree = Data(repeating: 7, count: 33).base64EncodedString()
        let zeros = Data(repeating: 0, count: 32).base64EncodedString()
        for key in [nil, "", "REPLACE_WITH_YOUR_PUBLIC_KEY", "%%%%", thirtyOne, thirtyThree, zeros] {
            XCTAssertFalse(UpdateConfiguration.evaluate(feedURL: "https://example.com/a.xml", publicKey: key).isReady, "\(key ?? "nil")")
        }
    }

    func testTheReasonNamesWhatIsMissing() {
        guard case .unavailable(let reason) = UpdateConfiguration.evaluate(infoDictionary: ["SUFeedURL": "https://example.com/a.xml"]) else {
            return XCTFail("expected unavailable")
        }
        XCTAssertTrue(reason.contains("SUPublicEDKey"))
        guard case .unavailable(let none) = UpdateConfiguration.evaluate(infoDictionary: nil) else { return XCTFail("expected unavailable") }
        XCTAssertTrue(none.contains("SUFeedURL"))
    }

    func testChannelFallsBackToStableAndBetaAddsTheBetaChannel() {
        let defaults = UserDefaults(suiteName: "tonystark.updates.\(UUID().uuidString)")!
        let store = UpdateChannelStore(defaults: defaults)
        XCTAssertEqual(store.channel, .stable)
        defaults.set("nightly", forKey: UpdateChannelStore.key)
        XCTAssertEqual(store.channel, .stable, "an unknown value must never opt a user in to pre-releases")
        store.channel = .beta
        XCTAssertEqual(UpdateChannelStore(defaults: defaults).channel, .beta)
        XCTAssertEqual(UpdateChannel.stable.allowedSparkleChannels, [])
        XCTAssertEqual(UpdateChannel.beta.allowedSparkleChannels, ["beta"])
    }

    func testAutomaticChecksStartUnansweredAndFollowTheStoredChoice() {
        let defaults = UserDefaults(suiteName: "tonystark.updates.\(UUID().uuidString)")!
        XCTAssertEqual(AutomaticCheckChoice(defaults: defaults), .unanswered)
        defaults.set(false, forKey: AutomaticCheckChoice.key)
        XCTAssertEqual(AutomaticCheckChoice(defaults: defaults), .disabled)
        defaults.set(true, forKey: AutomaticCheckChoice.key)
        XCTAssertEqual(AutomaticCheckChoice(defaults: defaults), .enabled)
    }

    func testUnavailableUpdaterDoesNothingAndExplainsWhy() {
        let defaults = UserDefaults(suiteName: "tonystark.updates.\(UUID().uuidString)")!
        let updater = UnavailableUpdater(reason: "dev build", defaults: defaults)
        updater.setAutomaticChecks(true)
        updater.checkForUpdates()
        XCTAssertEqual(updater.availability, .unavailable(reason: "dev build"))
        XCTAssertEqual(updater.automaticChecks, .unanswered, "an unavailable updater must not record consent it cannot honour")
    }
}
