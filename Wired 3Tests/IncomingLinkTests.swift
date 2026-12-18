import XCTest
@testable import Wired_Client

/// A link from a web page must not connect or download without the user agreeing.
final class IncomingLinkTests: XCTestCase {
    private func link(_ string: String) -> IncomingLink? { IncomingLink(URL(string: string)!) }

    func testLinkThatConnectsOrDownloadsNeedsAnAnswer() {
        XCTAssertEqual(link("wired://bob:secret@example.org:4871/Files/a.zip"),
                       IncomingLink(URL(string: "wired3://bob@example.org:4871/Files/a.zip")!))
        XCTAssertEqual(link("wired://bob@example.org")?.host, "example.org")
        XCTAssertNil(link("wired://bob@example.org")?.path)
        XCTAssertEqual(link("wired://example.org/?login=guest")?.login, "guest")
        XCTAssertEqual(link("wired:///Files/a%20b.zip")?.path, "/Files/a b.zip")
        XCTAssertTrue(link("wired://bob@example.org/x")?.question.contains("example.org") == true)
    }

    func testLinkThatOnlyOpensTheConnectionWindowDoesNot() {
        XCTAssertNil(link("wired://example.org"))
        XCTAssertNil(link("wired://example.org:4871/Files/a.zip"))
        XCTAssertNil(link("wired://"))
        XCTAssertNil(link("https://example.org/x"))
    }
}
