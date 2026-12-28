import XCTest
import SwiftUI
@testable import Wired_Client

/// Light formatting of chat and private messages.
final class ChatFormattingTests: XCTestCase {
    private func text(_ attributed: AttributedString) -> String { String(attributed.characters) }

    func testPlainTextIsUntouched() {
        let message = "Salut, 2 * 3 = 6 et fichier_de_test.txt"
        XCTAssertEqual(text(message.attributedForChat()), message)
    }

    func testBoldItalicAndStrikethrough() {
        let attributed = "Le **modèle exact** est *important*, ~~pas ça~~.".attributedForChat()
        XCTAssertEqual(text(attributed), "Le modèle exact est important, pas ça.")
        let intents = attributed.runs.compactMap { $0.inlinePresentationIntent }
        XCTAssertTrue(intents.contains { $0.contains(.stronglyEmphasized) })
        XCTAssertTrue(intents.contains { $0.contains(.emphasized) })
        XCTAssertTrue(intents.contains { $0.contains(.strikethrough) })
    }

    func testInlineCodeKeepsItsCharacters() {
        let attributed = "Tape `ls -la <dossier>` puis **entrée**.".attributedForChat()
        XCTAssertEqual(text(attributed), "Tape ls -la <dossier> puis entrée.")
        XCTAssertTrue(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true && $0.backgroundColor != nil })
    }

    func testFencedCodeBlockIsNotInterpreted() {
        let message = "Essaie :\n```swift\nlet a = *b* + **c**\n```\nvoilà"
        let attributed = message.attributedForChat()
        XCTAssertEqual(text(attributed), "Essaie :\nlet a = *b* + **c**\nvoilà")
        XCTAssertTrue(attributed.runs.contains { $0.backgroundColor != nil })
    }

    /// On one line there is no language name: the first word belongs to the code.
    func testACodeBlockOnOneLineKeepsItsFirstWord() {
        XCTAssertEqual(text("Un bloc : ```let reponse = 42``` fin".attributedForChat()), "Un bloc : let reponse = 42 fin")
    }

    /// A link whose text hides its address is how people get tricked in a chat.
    func testAMarkdownLinkCannotHideItsAddress() {
        let attributed = "Va sur [ta banque](https://exemple-piege.test/x) **vite**".attributedForChat()
        XCTAssertTrue(text(attributed).contains("https://exemple-piege.test/x"))
        for run in attributed.runs where run.link != nil {
            XCTAssertTrue(text(AttributedString(attributed[run.range])).contains("exemple-piege.test"))
        }
    }

    func testAddressesAreStillLinked() {
        let attributed = "Voir **ici** : https://example.org/page".attributedForChat()
        XCTAssertTrue(attributed.runs.contains { $0.link?.host == "example.org" })
    }

    func testAMessageIsCutAtItsCodeBlocks() {
        XCTAssertEqual("bonjour".chatPieces(), [.text("bonjour")])
        XCTAssertEqual("Voici :\n```perl\nprint 1;\n```\nEt voilà.".chatPieces(),
                       [.text("Voici :"), .code("print 1;"), .text("Et voilà.")])
        XCTAssertEqual("```ls -l```".chatPieces(), [.code("ls -l")])
    }

    /// Once clicked, a selectable text is drawn by AppKit, which gave empty lines more height
    /// when the text had links: the text slid down and its last line was cut.
    func testBlankLinesHoldASpaceSoTheyKeepTheirHeight() {
        let post = "**Download:** https://example.org/a\n\n**Install:** https://example.org/b\n"
        XCTAssertEqual(text(post.attributedWithMarkdownAndDetectedLinks()),
                       "Download: https://example.org/a\n \nInstall: https://example.org/b\n ")
        XCTAssertEqual(text("a\n\nb https://example.org".attributedWithDetectedLinks()), "a\n \nb https://example.org")
        XCTAssertEqual(text("**a**\n\nb".attributedForChat()), "a\n \nb")
        XCTAssertEqual(text("a\nb".attributedForChat()), "a\nb")
        // The links are still found where they are.
        let linked = "a\n\nhttps://example.org/x".attributedWithDetectedLinks()
        XCTAssertEqual(linked.runs.compactMap { $0.link?.absoluteString }, ["https://example.org/x"])
    }
}
