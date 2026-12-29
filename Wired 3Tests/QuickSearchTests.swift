//
//  QuickSearchTests.swift
//  Wired 3Tests
//
//  Search Everywhere: matching and ranking, the words set off, the answers of several servers put
//  together, typing that replaces a search, and servers without the right to search.
//

import Foundation
import SwiftData
import SwiftUI
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
private final class FakeProvider: QuickSearchProvider {
    var serverList: [QuickSearchServer] = []
    var local: (QuickSearchQuery) -> [QuickSearchResult] = { _ in [] }
    /// How long each server takes to answer, by query.
    var delays: [String: Duration] = [:]
    var failing: Set<UUID> = []
    private(set) var asked: [(QuickSearchSection, UUID, String)] = []
    private(set) var localQueries: [String] = []

    func servers() -> [QuickSearchServer] { serverList }

    func localResults(for query: QuickSearchQuery) -> [QuickSearchResult] {
        localQueries.append(query.text)
        return local(query)
    }

    func remoteResults(_ section: QuickSearchSection, of server: QuickSearchServer,
                       for query: QuickSearchQuery) async throws -> [QuickSearchResult] {
        asked.append((section, server.id, query.text))
        if let delay = delays[query.text] { try? await Task.sleep(for: delay) }
        if failing.contains(server.id) { throw CancellationError() }
        return [result(section, server: server, title: "\(query.text) on \(server.name)")]
    }
}

private func result(_ section: QuickSearchSection, server: QuickSearchServer?, title: String, score: Int = 500,
                    date: Date? = nil, key: String? = nil) -> QuickSearchResult {
    QuickSearchResult(section: section, serverID: server?.id, serverName: server?.name ?? "", title: title, date: date,
                      score: score, target: .server(id: server?.id ?? UUID(), isConnected: true, hostname: "", login: ""),
                      key: key ?? title)
}

@MainActor
@Suite(.serialized)
struct QuickSearchTests {
    private let alpha = QuickSearchServer(id: UUID(), name: "Alpha", remoteSections: [.boards, .files])
    private let beta = QuickSearchServer(id: UUID(), name: "Beta", remoteSections: [.boards, .files])

    // MARK: - Matching

    @Test func queriesStartAtTwoLetters() {
        #expect(!QuickSearchQuery(" a ").isSearchable)
        #expect(QuickSearchQuery("ab").isSearchable)
        #expect(QuickSearchQuery("  sauce   tomate ").tokens == ["sauce", "tomate"])
    }

    @Test func exactBeforePrefixBeforeWordBeforeInside() throws {
        let query = QuickSearchQuery("mix")
        let exact = try #require(QuickSearchMatcher.score("Mix", query))
        let prefix = try #require(QuickSearchMatcher.score("Mixtape", query))
        let word = try #require(QuickSearchMatcher.score("The mixtape", query))
        let inside = try #require(QuickSearchMatcher.score("Remix", query))
        #expect(exact > prefix && prefix > word && word > inside)
    }

    @Test func everyWordMustBeFoundInAnyOrder() {
        #expect(QuickSearchMatcher.score("Tomato sauce recipe", QuickSearchQuery("sauce tomato")) != nil)
        #expect(QuickSearchMatcher.score("Tomato soup", QuickSearchQuery("sauce tomato")) == nil)
    }

    @Test func accentsAndCaseDoNotMatter() {
        #expect(QuickSearchMatcher.score("Café Crème", QuickSearchQuery("cafe creme")) != nil)
        #expect(QuickSearchMatcher.score("ÉTÉ", QuickSearchQuery("été")) == 1000)
    }

    @Test func aTitleCountsMoreThanTheRest() throws {
        let query = QuickSearchQuery("nark")
        let inTitle = try #require(QuickSearchMatcher.score(title: "Nark", others: [], query))
        let inStatus = try #require(QuickSearchMatcher.score(title: "Someone", others: ["talks to nark"], query))
        #expect(inTitle > inStatus)
        // The words may be split between the title and the rest.
        #expect(QuickSearchMatcher.score(title: "Release notes", others: ["beta 31"], QuickSearchQuery("release beta")) != nil)
    }

    @Test func rankingKeepsTheMostRecentAmongEquals() {
        let old = result(.chats, server: alpha, title: "a", date: Date(timeIntervalSince1970: 10))
        let new = result(.chats, server: alpha, title: "b", date: Date(timeIntervalSince1970: 20))
        let better = result(.chats, server: alpha, title: "c", score: 900, date: Date(timeIntervalSince1970: 1))
        #expect([old, new, better].sorted(by: QuickSearchResult.ranks).map(\.title) == ["c", "b", "a"])
    }

    // MARK: - Words set off

    @Test func highlightRangesAreMergedAndInOrder() {
        let text = "Le café de Café-Théâtre"
        let ranges = QuickSearchMatcher.ranges(in: text, QuickSearchQuery("cafe"))
        #expect(ranges.map { String(text[$0]) } == ["café", "Café"])

        let overlapping = "abcdef"
        let merged = QuickSearchMatcher.ranges(in: overlapping, QuickSearchQuery("abc cde"))
        #expect(merged.map { String(overlapping[$0]) } == ["abcde"])
        #expect(QuickSearchMatcher.ranges(in: "nothing here", QuickSearchQuery("zz")).isEmpty)
    }

    @Test func theHighlightedTextKeepsItsCharacters() {
        let attributed = QuickSearchMatcher.highlighted("Une crème brûlée", QuickSearchQuery("creme"))
        #expect(String(attributed.characters) == "Une crème brûlée")
        let marked = attributed.runs.filter { $0.backgroundColor != nil }.map { String(attributed[$0.range].characters) }
        #expect(marked == ["crème"])
    }

    @Test func anExcerptIsCutAroundTheFirstWord() {
        let long = String(repeating: "blah ", count: 60) + "needle" + String(repeating: " blah", count: 60)
        let excerpt = QuickSearchMatcher.excerpt(of: long, QuickSearchQuery("needle"), radius: 30)
        #expect(excerpt.contains("needle"))
        #expect(excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
        #expect(excerpt.count <= 62)
        #expect(QuickSearchMatcher.excerpt(of: "short\ntext", QuickSearchQuery("text")) == "short text")
    }

    // MARK: - Several servers

    @Test func answersOfSeveralServersAreMergedAndRanked() {
        var set = QuickSearchResultSet()
        set.expect(.files, from: alpha.id)
        set.expect(.files, from: beta.id)
        set.receive([result(.files, server: alpha, title: "low", score: 100)], in: .files, from: alpha.id)
        #expect(set.isWaiting(.files))
        set.receive([result(.files, server: beta, title: "high", score: 900)], in: .files, from: beta.id)
        set.finish(.files, from: alpha.id)
        set.finish(.files, from: beta.id)
        #expect(!set.isWaiting(.files))
        #expect(set.results(in: .files).map(\.title) == ["high", "low"])
        #expect(set.results(in: .files, server: alpha.id).map(\.title) == ["low"])
        // A second answer of a server replaces its first.
        set.receive([result(.files, server: alpha, title: "again", score: 100)], in: .files, from: alpha.id)
        #expect(set.results(in: .files).map(\.title) == ["high", "again"])
    }

    @Test func oneServerCannotFillASectionAlone() {
        var set = QuickSearchResultSet()
        let many = (0..<200).map { result(.boards, server: alpha, title: "post \($0)") }
        set.receive(many, in: .boards, from: alpha.id)
        #expect(set.results(in: .boards).count == QuickSearchResultSet.limitPerServer)
    }

    @Test func theLayoutShowsAFewPerSectionThenAllOfOne() {
        var set = QuickSearchResultSet()
        set.setLocal((0..<8).map { result(.people, server: alpha, title: "person \($0)") }
                     + [result(.servers, server: alpha, title: "Alpha")])
        let all = QuickSearchLayout(results: set, only: nil, server: nil)
        #expect(all.groups.map(\.section) == [.servers, .people])
        #expect(all.groups[1].rows.count == QuickSearchLayout.linesPerSectionWhenAll + 1)
        #expect(all.groups[1].rows.last == .showAll(.people, count: 8))
        let people = QuickSearchLayout(results: set, only: .people, server: nil)
        #expect(people.rows.count == 8)
    }

    @Test func theKeyboardMovesAcrossSections() throws {
        var set = QuickSearchResultSet()
        set.setLocal([result(.servers, server: alpha, title: "s1"), result(.servers, server: alpha, title: "s2"),
                      result(.chats, server: alpha, title: "c1")])
        let layout = QuickSearchLayout(results: set, only: nil, server: nil)
        let first = try #require(layout.row(after: nil, step: 1))
        let second = try #require(layout.row(after: first.id, step: 1))
        let third = try #require(layout.row(after: second.id, step: 1))
        #expect(third.section == .chats)
        #expect(layout.row(after: third.id, step: 1) == third)
        #expect(layout.firstRow(ofSectionAfter: first.id, step: 1)?.section == .chats)
        // Round the end.
        #expect(layout.firstRow(ofSectionAfter: third.id, step: 1) == first)
        #expect(layout.firstRow(ofSectionAfter: first.id, step: -1)?.section == .chats)
    }

    // MARK: - Rights

    @Test func aServerWithoutTheRightIsNotAsked() {
        let both = QuickSearchServer.remoteSections { _ in true }
        #expect(both == [.boards, .files])
        let boardsOnly = QuickSearchServer.remoteSections { $0 == "wired.account.board.search_boards" }
        #expect(boardsOnly == [.boards])
        // An older server, which says nothing of these rights.
        #expect(QuickSearchServer.remoteSections { _ in false }.isEmpty)
    }

    @Test func theEngineAsksOnlyWhatEachServerMaySearch() async {
        let provider = FakeProvider()
        let noRights = QuickSearchServer(id: UUID(), name: "Old", remoteSections: [])
        provider.serverList = [alpha, noRights]
        let engine = QuickSearchEngine(provider: provider, pause: .zero)
        engine.text = "mix"
        await engine.settle()
        #expect(Set(provider.asked.map(\.1)) == [alpha.id])
        #expect(engine.results.results(in: .files).map(\.title) == ["mix on Alpha"])
        #expect(!engine.results.isWaitingForAny)
    }

    @Test func aServerThatFailsLeavesNoTraceAndStopsWaiting() async {
        let provider = FakeProvider()
        provider.serverList = [alpha, beta]
        provider.failing = [beta.id]
        let engine = QuickSearchEngine(provider: provider, pause: .zero)
        engine.text = "mix"
        await engine.settle()
        #expect(engine.results.results(in: .boards).map(\.serverID) == [alpha.id])
        #expect(!engine.results.isWaitingForAny)
    }

    // MARK: - Typing

    @Test func typingWaitsForAPause() async throws {
        let provider = FakeProvider()
        let engine = QuickSearchEngine(provider: provider, pause: .milliseconds(150))
        engine.text = "mi"
        engine.text = "mix"
        engine.text = "mixt"
        try await Task.sleep(for: .milliseconds(50))
        #expect(provider.localQueries.isEmpty)
        await engine.settle()
        #expect(provider.localQueries == ["mixt"])
    }

    @Test func anAnswerToAReplacedSearchIsDropped() async throws {
        let provider = FakeProvider()
        provider.serverList = [alpha]
        provider.delays = ["old": .milliseconds(200)]
        let engine = QuickSearchEngine(provider: provider, pause: .zero)
        engine.text = "old"
        // Let the first search go out to the server.
        try await Task.sleep(for: .milliseconds(50))
        engine.text = "new"
        await engine.settle()
        try await Task.sleep(for: .milliseconds(250))
        #expect(provider.asked.contains { $0.2 == "old" })
        #expect(engine.results.results(in: .files).map(\.title) == ["new on Alpha"])
        #expect(engine.answeredQuery?.text == "new")
    }

    @Test func tooShortATextClearsTheResults() async {
        let provider = FakeProvider()
        provider.local = { query in [result(.chats, server: nil, title: query.text)] }
        let engine = QuickSearchEngine(provider: provider, pause: .zero)
        engine.text = "hello"
        await engine.settle()
        #expect(!engine.results.isEmpty)
        engine.text = "h"
        #expect(engine.results.isEmpty)
        #expect(engine.answeredQuery == nil)
    }

    // MARK: - The panel's keys and recent searches

    @Test func escapeEmptiesTheFieldThenCloses() async {
        let defaults = UserDefaults(suiteName: "QuickSearchTests-\(UUID())")!
        let model = QuickSearchPanelModel(engine: QuickSearchEngine(provider: FakeProvider(), pause: .zero),
                                          recents: QuickSearchRecents(defaults: defaults))
        var closed = 0
        model.close = { closed += 1 }
        model.engine.text = "something"
        model.escape()
        #expect(model.engine.text.isEmpty)
        #expect(closed == 0)
        model.escape()
        #expect(closed == 1)
    }

    @Test func recentSearchesAreFewAndWithoutDoubles() throws {
        let defaults = try #require(UserDefaults(suiteName: "QuickSearchTests-\(UUID())"))
        let recents = QuickSearchRecents(defaults: defaults)
        recents.add("a")
        #expect(recents.all.isEmpty)
        for index in 0..<12 { recents.add("query \(index)") }
        recents.add("QUERY 5")
        #expect(recents.all.count == QuickSearchRecents.limit)
        #expect(recents.all.first == "QUERY 5")
        #expect(recents.all.filter { $0.lowercased() == "query 5" }.count == 1)
    }

    // MARK: - Private messages of favorites not connected

    private func keptStore() throws -> (ModelContainer, Bookmark) {
        let schema = Schema([Bookmark.self, StoredChatMessage.self, StoredPrivateConversation.self, StoredPrivateMessage.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let bookmark = Bookmark(name: "Le jardin", hostname: "jardin.example", login: "Nark")
        context.insert(bookmark)
        let conversation = StoredPrivateConversation(
            conversationID: UUID(), connectionKey: "jardin.example|nark", title: "Mirabelle", participantNick: "Mirabelle",
            participantUserID: 4, participantLogin: "mirabelle", unreadMessagesCount: 0, lastUpdatedAt: Date())
        context.insert(conversation)
        context.insert(StoredPrivateMessage(eventID: UUID(), senderNick: "Mirabelle", senderUserID: 4, senderIcon: nil,
                                            text: "Les tomates sont mûres", date: Date(), isFromCurrentUser: false,
                                            attachmentDescriptorsData: nil, conversation: conversation))
        // Kept for a server that is no longer a favorite: nowhere to open it.
        let stray = StoredPrivateConversation(
            conversationID: UUID(), connectionKey: "ailleurs.example|nark", title: "Basile", participantNick: "Basile",
            participantUserID: 5, participantLogin: nil, unreadMessagesCount: 0, lastUpdatedAt: Date())
        context.insert(stray)
        context.insert(StoredPrivateMessage(eventID: UUID(), senderNick: "Basile", senderUserID: 5, senderIcon: nil,
                                            text: "Des tomates aussi", date: Date(), isFromCurrentUser: false,
                                            attachmentDescriptorsData: nil, conversation: stray))
        try context.save()
        return (container, bookmark)
    }

    @Test func messagesKeptForAFavoriteNotConnectedAreFound() throws {
        let (container, bookmark) = try keptStore()
        let provider = QuickSearchLiveProvider(controller: ConnectionController(socketClient: SocketClient()), container: container)
        let found = provider.localResults(for: QuickSearchQuery("tomates")).filter { $0.section == .messages }
        #expect(found.count == 1)
        let result = try #require(found.first)
        #expect(result.serverID == bookmark.id)
        #expect(result.serverName == "Le jardin")
        guard case .conversation(let connectionID, _, let messageID, let nick, _) = result.target else {
            Issue.record("not a conversation")
            return
        }
        #expect(connectionID == bookmark.id)
        #expect(messageID != nil)
        #expect(nick == "Mirabelle")

        // The person's name finds the conversation itself.
        let byName = provider.localResults(for: QuickSearchQuery("mirabelle")).filter { $0.section == .messages }
        #expect(byName.contains { if case .conversation(_, _, nil, _, _) = $0.target { return true } else { return false } })
    }
}
