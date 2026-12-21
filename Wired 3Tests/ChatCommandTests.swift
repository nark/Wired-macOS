import XCTest
@testable import Wired_Client

/// Slash commands of the chat: which ones exist, and which never leave this Mac.
final class ChatCommandTests: XCTestCase {
    func testParseReadsTheFirstWord() {
        XCTAssertEqual(ChatCommand.parse("/help"), .help)
        XCTAssertEqual(ChatCommand.parse("/help me"), .help)
        XCTAssertEqual(ChatCommand.parse("/me waves"), .me)
        XCTAssertEqual(ChatCommand.parse("/stats"), .stats)
    }

    func testParseRefusesWhatIsNotACommand() {
        XCTAssertNil(ChatCommand.parse("/unknown"))
        XCTAssertNil(ChatCommand.parse("/helpme"))
        XCTAssertNil(ChatCommand.parse(""))
        XCTAssertNil(ChatCommand.parse("hello /help"))
    }

    func testHelpStatsAndClearStayLocal() {
        let local = ChatCommand.allCases.filter(\.isLocal)
        XCTAssertEqual(Set(local), [.help, .stats, .clear])
    }

    func testHelpListsEveryCommand() {
        let help = ChatCommand.helpText
        for command in ChatCommand.allCases {
            XCTAssertTrue(help.contains(command.rawValue), "\(command.rawValue) is missing from /help")
            XCTAssertTrue(help.contains(command.usage))
        }
        XCTAssertEqual(help.split(separator: "\n").count, ChatCommand.allCases.count + 1)
    }

    func testStatsTextCarriesTheServerFigures() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let text = ChatCommand.statsText(
            serverName: "The Workshop",
            serverVersion: "3.0",
            filesCount: UInt64(1234),
            filesSize: UInt64.max,
            startTime: start,
            now: start.addingTimeInterval(3 * 3600 + 120)
        )
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "The Workshop (3.0)")
        XCTAssertTrue(lines[1].contains("3"))
        XCTAssertTrue(lines[2].contains("1234"))
    }

    func testStatsTextSurvivesAStartTimeInTheFuture() {
        let now = Date()
        let text = ChatCommand.statsText(
            serverName: "S", serverVersion: "1", filesCount: 0, filesSize: 0,
            startTime: now.addingTimeInterval(60), now: now
        )
        XCTAssertEqual(text.split(separator: "\n").count, 3)
    }
}
