import XCTest
import WiredSwift
@testable import Wired_Client

/// A thread, a post or a file talked about in a chat: a card in its message, its words around it.
final class SharedItemsTests: XCTestCase {
    private let thread = "wired3:///?board=Restoration&thread=1F2E3D4C-0000-4000-8000-000000000001"

    func testAMessageWithoutSharedThingsIsLeftAlone() {
        XCTAssertNil("Hello everyone".sharedPieces)
        XCTAssertNil("Look at wired3:///Archives/a.pdf please".sharedPieces)
    }

    func testTheWordsAndTheCard() throws {
        let link = try XCTUnwrap(WiredLink(thread))
        XCTAssertEqual("@Léa what do you think?\nMac SE — \(thread)".sharedPieces,
                       [.text("@Léa what do you think?"), .shared(title: "Mac SE", link: link)])
    }

    func testALinkToAnotherServerStaysAsItWasSaid() {
        let other = "Mac SE — wired3://example.org/?thread=1F2E3D4C-0000-4000-8000-000000000001"
        XCTAssertNil(other.sharedPieces)
    }

    func testTheExcerptOfAPost() {
        let text = "> quoted\n**Careful** with C3: [schema](attachment://1F2E3D4C-0000-4000-8000-000000000001)\n\nsee `notes`"
        XCTAssertEqual(text.sharedExcerpt(), "Careful with C3: schema see notes")
        XCTAssertEqual(String(repeating: "a", count: 300).sharedExcerpt(limit: 10), "aaaaaaaaaa…")
    }

    func testListsAndNotificationsTellItByItsTitle() {
        XCTAssertEqual("Look\nMac SE — \(thread)".withSharedItemsByTitle, "Look Mac SE")
        XCTAssertEqual("wired3:///Archives/a.pdf".withSharedItemsByTitle, "a.pdf")
        XCTAssertEqual("Nothing shared".withSharedItemsByTitle, "Nothing shared")
    }
}
