import XCTest
@testable import LokalBot

@MainActor
final class AppUpdateManagerTests: XCTestCase {
    func testPlaceholderKeyDisablesUpdaterEvenWhenForkFeedIsConfigured() {
        XCTAssertFalse(AppUpdateManager.isUsableConfiguration(
            feed: "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
            publicKey: AppUpdateManager.publicKeyPlaceholder))
        XCTAssertFalse(AppUpdateManager.isUsableConfiguration(
            feed: "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
            publicKey: nil))
    }

    func testValidSparkleKeyRequiresAnHttpsGithubLatestFeed() {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        XCTAssertTrue(AppUpdateManager.isUsableConfiguration(
            feed: "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
            publicKey: key))
        XCTAssertTrue(AppUpdateManager.isUsableConfiguration(
            feed: "https://github.com/stevyhacker/lokalbot/releases/latest/download/appcast.xml",
            publicKey: key))
        for feed in [
            "http://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
            "https://example.com/1tuz/LokalBot/releases/latest/download/appcast.xml",
            "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml?redirect=1",
            "https://github.com/1tuz/LokalBot/releases/latest/download/other.xml",
        ] {
            XCTAssertFalse(AppUpdateManager.isUsableConfiguration(feed: feed, publicKey: key), feed)
        }
    }

    func testMalformedOrWrongLengthSparkleKeysDisableUpdater() {
        let feed = "https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml"
        XCTAssertFalse(AppUpdateManager.isUsableConfiguration(feed: feed, publicKey: "not-base64"))
        XCTAssertFalse(AppUpdateManager.isUsableConfiguration(
            feed: feed, publicKey: Data(repeating: 1, count: 31).base64EncodedString()))
    }
}
