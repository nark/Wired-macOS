import XCTest
@testable import Wired_Client

/// Which updates are looked for, and who is offered a beta.
final class UpdateConfigurationTests: XCTestCase {
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    private func configuration(feed: String = "https://example.org/a.xml", key: String? = nil, channel: String = "stable") -> UpdateConfiguration {
        UpdateConfiguration(info: ["SUFeedURL": feed, "SUPublicEDKey": key ?? self.key, "WiredReleaseChannel": channel, "WiredReleaseName": ""])
    }

    func testABuildWithoutKeyOrWithAnUnprotectedFeedDoesNotLookForUpdates() {
        XCTAssertTrue(configuration().isUsable)
        XCTAssertFalse(configuration(key: "").isUsable)
        XCTAssertFalse(configuration(key: "c2hvcnQ=").isUsable)
        XCTAssertFalse(configuration(feed: "http://example.org/a.xml").isUsable)
        XCTAssertFalse(configuration(feed: "").isUsable)
    }

    func testAFinalVersionNeverReceivesBetasUnlessAsked() {
        XCTAssertEqual(configuration().allowedChannels(chosen: nil), [])
        XCTAssertEqual(configuration(channel: "").allowedChannels(chosen: nil), [], "an unknown build is treated as a final version")
        XCTAssertEqual(configuration().allowedChannels(chosen: true), ["beta"])
    }

    func testABetaReceivesTheNextOnesUnlessRefused() {
        XCTAssertEqual(configuration(channel: "beta").allowedChannels(chosen: nil), ["beta"])
        XCTAssertEqual(configuration(channel: "beta").allowedChannels(chosen: false), [])
    }

    func testVersionsWithTheSameNameShowTheirBuild() {
        XCTAssertTrue(UpdateConfiguration.names(update: "3.0 beta 27", updateBuild: "53", current: "3.0 beta 26", currentBuild: "52")
            == ("3.0 beta 27", "3.0 beta 26"))
        XCTAssertTrue(UpdateConfiguration.names(update: "3.0", updateBuild: "53", current: "3.0", currentBuild: "52")
            == ("3.0 (53)", "3.0 (52)"))
    }

    /// The settings a stolen website could otherwise profit from; `sparkle-appcast.py` checks
    /// the same ones in the released application.
    func testTheApplicationKeepsItsProtections() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        for (setting, expected) in [("SURequireSignedFeed", true), ("SUVerifyUpdateBeforeExtraction", true), ("SURequireFeedBundleIdentifier", true),
                                    ("SUAllowsKeyRotationBeforeExtraction", false), ("SUAllowsPackageUpdates", false),
                                    ("SUAllowsAutomaticUpdates", false), ("SUEnableSystemProfiling", false)] {
            XCTAssertEqual(info[setting] as? Bool, expected, setting)
        }
        XCTAssertEqual(info["SUSignedFeedFailureExpirationInterval"] as? Int, 0)
    }
}
