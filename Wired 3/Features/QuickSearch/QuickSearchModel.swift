//
//  QuickSearchModel.swift
//  Wired 3
//
//  Search Everywhere: what is looked for, where, how a result ranks, and how the answers of
//  several servers are put together. No AppKit here: the logic is tested on its own.
//

import Foundation
import SwiftUI

/// The parts of the panel, in the order they are shown.
enum QuickSearchSection: Int, CaseIterable, Identifiable, Hashable {
    case servers, people, chats, messages, boards, files

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .servers: return String(localized: "quicksearch.section.servers", defaultValue: "Servers")
        case .people: return String(localized: "People")
        case .chats: return String(localized: "Chats")
        case .messages: return String(localized: "Messages")
        case .boards: return String(localized: "Boards")
        case .files: return String(localized: "Files")
        }
    }

    var systemImage: String {
        switch self {
        case .servers: return "server.rack"
        case .people: return "person.2"
        case .chats: return "bubble.left.and.bubble.right"
        case .messages: return "envelope"
        case .boards: return "text.bubble"
        case .files: return "folder"
        }
    }

    /// Answered by the servers, not from what this Mac keeps.
    var isAskedOfServers: Bool { self == .boards || self == .files }

    /// The account right a server asks for before it searches.
    var serverRight: String? {
        switch self {
        case .boards: return "wired.account.board.search_boards"
        case .files: return "wired.account.file.search_files"
        default: return nil
        }
    }
}

/// What the user typed, ready to be compared.
struct QuickSearchQuery: Equatable {
    static let minimumLength = 2

    let text: String
    /// The words, each to be found.
    let tokens: [String]

    init(_ raw: String) {
        text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isSearchable: Bool { text.count >= Self.minimumLength }
}

// MARK: - Matching

enum QuickSearchMatcher {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// How well a text answers the query; nil when it does not. Every word must be found.
    static func score(_ text: String, _ query: QuickSearchQuery) -> Int? {
        guard !query.tokens.isEmpty, !text.isEmpty else { return nil }
        if let range = text.range(of: query.text, options: options) {
            if range == text.startIndex..<text.endIndex { return 1000 }
            if range.lowerBound == text.startIndex { return 800 }
            if isWordStart(range.lowerBound, in: text) { return 600 }
            return 400
        }
        var score = 200
        for token in query.tokens {
            guard let range = text.range(of: token, options: options) else { return nil }
            if isWordStart(range.lowerBound, in: text) { score += 50 }
        }
        return score
    }

    /// The best of a title and other texts; a match in the title counts more.
    static func score(title: String, others: [String], _ query: QuickSearchQuery) -> Int? {
        let titleScore = score(title, query)
        let otherScore = others.compactMap { score($0, query) }.max().map { $0 - 150 }
        switch (titleScore, otherScore) {
        case let (title?, other?): return max(title, other)
        case let (title?, nil): return title
        case let (nil, other?): return max(other, 1)
        default:
            // The words may be spread over the title and the rest.
            let all = ([title] + others).joined(separator: " ")
            return score(all, query).map { max($0 - 200, 1) }
        }
    }

    private static func isWordStart(_ index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return !(previous.isLetter || previous.isNumber)
    }

    /// Where the query's words are in the text, merged, in order.
    static func ranges(in text: String, _ query: QuickSearchQuery) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let needles = ([query.text] + query.tokens).filter { !$0.isEmpty }
        var found: [Range<String.Index>] = []
        for needle in Set(needles) {
            var start = text.startIndex
            while start < text.endIndex, let range = text.range(of: needle, options: options, range: start..<text.endIndex) {
                found.append(range)
                start = range.upperBound
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// The text on one line, cut around the first word found.
    static func excerpt(of text: String, _ query: QuickSearchQuery, radius: Int = 60) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard line.count > radius * 2, let first = ranges(in: line, query).first else {
            return line.count > radius * 2 ? String(line.prefix(radius * 2)) + "…" : line
        }
        let lower = line.index(first.lowerBound, offsetBy: -radius / 2, limitedBy: line.startIndex) ?? line.startIndex
        let upper = line.index(lower, offsetBy: radius * 2, limitedBy: line.endIndex) ?? line.endIndex
        var excerpt = String(line[lower..<upper]).trimmingCharacters(in: .whitespaces)
        if lower > line.startIndex { excerpt = "…" + excerpt }
        if upper < line.endIndex { excerpt += "…" }
        return excerpt
    }

    /// The text with the words found set off.
    static func highlighted(_ text: String, _ query: QuickSearchQuery, color: Color = .yellow.opacity(0.45)) -> AttributedString {
        var attributed = AttributedString(text)
        for range in ranges(in: text, query) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].backgroundColor = color
            attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
        }
        return attributed
    }
}

// MARK: - Results

struct QuickSearchResult: Identifiable, Hashable {
    /// A line of a chat, live or from the history kept on this Mac.
    struct ChatLine: Hashable {
        /// The open connection it belongs to, if any.
        var connectionID: UUID?
        /// "host|login": where the history keeps it.
        var historyKey: String?
        let chatID: UInt32
        let chatName: String
        /// Its id in the chat on screen, when it is there.
        var liveMessageID: UUID?
        /// Its id in the history, when it is kept.
        var storedID: UUID?
        var dayKey: String?
        let nick: String
        let text: String
        let date: Date
    }

    enum Target: Hashable {
        case server(id: UUID, isConnected: Bool, hostname: String, login: String)
        case person(connectionID: UUID, userID: UInt32, nick: String, status: String, login: String, icon: Data, idle: Bool)
        case chat(connectionID: UUID, chatID: UInt32, isPrivate: Bool, topic: String?, userCount: Int)
        case chatLine(ChatLine)
        case conversation(connectionID: UUID, conversationID: UUID, messageID: UUID?, nick: String, text: String)
        case boardPost(connectionID: UUID, boardPath: String, threadUUID: String, postUUID: String?, nick: String, snippet: String)
        case file(connectionID: UUID, item: FileItem)
    }

    let section: QuickSearchSection
    /// The connection (or the favorite) it comes from.
    let serverID: UUID?
    let serverName: String
    let title: String
    var subtitle: String = ""
    /// The text the words were found in, cut around them.
    var excerpt: String?
    var date: Date?
    var score: Int
    let target: Target
    let key: String

    var id: String { "\(section.rawValue)|\(serverID?.uuidString ?? serverName)|\(key)" }

    /// Best first; the most recent among equals.
    static func ranks(_ lhs: QuickSearchResult, before rhs: QuickSearchResult) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        switch (lhs.date, rhs.date) {
        case let (left?, right?) where left != right: return left > right
        case (.some, nil): return true
        case (nil, .some): return false
        default: return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }
}

/// A connected server, and what it may be asked.
struct QuickSearchServer: Identifiable, Equatable {
    let id: UUID
    let name: String
    /// Boards and Files, when the account has the right to search them.
    let remoteSections: [QuickSearchSection]

    /// Only the sections the account may search; a server that does not say the right is not asked.
    static func remoteSections(granted: (String) -> Bool) -> [QuickSearchSection] {
        QuickSearchSection.allCases.filter { section in
            guard section.isAskedOfServers, let right = section.serverRight else { return false }
            return granted(right)
        }
    }
}

/// The results of one search: those found on this Mac at once, those of the servers as they come.
struct QuickSearchResultSet: Equatable {
    static let limitPerServer = 50
    static let limitPerSection = 150

    private(set) var bySection: [QuickSearchSection: [QuickSearchResult]] = [:]
    /// The servers still to answer, by section.
    private(set) var waiting: [QuickSearchSection: Set<UUID>] = [:]

    /// The sections this Mac answers, replaced at once.
    mutating func setLocal(_ results: [QuickSearchResult]) {
        for section in QuickSearchSection.allCases where !section.isAskedOfServers {
            bySection[section] = Self.ordered(results.filter { $0.section == section }, limit: Self.limitPerSection)
        }
    }

    mutating func expect(_ section: QuickSearchSection, from server: UUID) {
        waiting[section, default: []].insert(server)
    }

    /// A server's answer: replaces what it said before in that section.
    mutating func receive(_ results: [QuickSearchResult], in section: QuickSearchSection, from server: UUID) {
        let others = (bySection[section] ?? []).filter { $0.serverID != server }
        let mine = Self.ordered(results.filter { $0.section == section }, limit: Self.limitPerServer)
        bySection[section] = Self.ordered(others + mine, limit: Self.limitPerSection)
    }

    mutating func finish(_ section: QuickSearchSection, from server: UUID) {
        waiting[section]?.remove(server)
        if waiting[section]?.isEmpty == true { waiting[section] = nil }
    }

    func isWaiting(_ section: QuickSearchSection) -> Bool { !(waiting[section]?.isEmpty ?? true) }
    var isWaitingForAny: Bool { waiting.values.contains { !$0.isEmpty } }

    func results(in section: QuickSearchSection, server: UUID? = nil) -> [QuickSearchResult] {
        let all = bySection[section] ?? []
        guard let server else { return all }
        return all.filter { $0.serverID == server }
    }

    var isEmpty: Bool { bySection.values.allSatisfy(\.isEmpty) }

    private static func ordered(_ results: [QuickSearchResult], limit: Int) -> [QuickSearchResult] {
        var seen = Set<String>()
        let unique = results.filter { seen.insert($0.id).inserted }
        return Array(unique.sorted(by: QuickSearchResult.ranks).prefix(limit))
    }
}

// MARK: - Layout

/// A line of the list: a result, or the line that shows all of a section.
enum QuickSearchRow: Identifiable, Hashable {
    case result(QuickSearchResult)
    case showAll(QuickSearchSection, count: Int)

    var id: String {
        switch self {
        case .result(let result): return result.id
        case .showAll(let section, _): return "all-\(section.rawValue)"
        }
    }

    var section: QuickSearchSection {
        switch self {
        case .result(let result): return result.section
        case .showAll(let section, _): return section
        }
    }
}

/// The sections and lines shown for a set of results, and the moves of the keyboard among them.
struct QuickSearchLayout: Equatable {
    /// With every section shown, each shows its best few.
    static let linesPerSectionWhenAll = 5

    let groups: [(section: QuickSearchSection, rows: [QuickSearchRow])]

    static func == (lhs: QuickSearchLayout, rhs: QuickSearchLayout) -> Bool {
        lhs.groups.map(\.section) == rhs.groups.map(\.section) && lhs.groups.map(\.rows) == rhs.groups.map(\.rows)
    }

    init(results: QuickSearchResultSet, only: QuickSearchSection?, server: UUID?) {
        var groups: [(QuickSearchSection, [QuickSearchRow])] = []
        for section in QuickSearchSection.allCases where only == nil || only == section {
            let found = results.results(in: section, server: server)
            guard !found.isEmpty else { continue }
            if only == nil, found.count > Self.linesPerSectionWhenAll {
                let shown = found.prefix(Self.linesPerSectionWhenAll).map(QuickSearchRow.result)
                groups.append((section, shown + [.showAll(section, count: found.count)]))
            } else {
                groups.append((section, found.map(QuickSearchRow.result)))
            }
        }
        self.groups = groups
    }

    var rows: [QuickSearchRow] { groups.flatMap(\.rows) }

    /// The line `step` lines away, staying within the list.
    func row(after id: String?, step: Int) -> QuickSearchRow? {
        let rows = rows
        guard !rows.isEmpty else { return nil }
        guard let id, let index = rows.firstIndex(where: { $0.id == id }) else {
            return step >= 0 ? rows.first : rows.last
        }
        return rows[min(max(index + step, 0), rows.count - 1)]
    }

    /// The first line of the next (or previous) section, going round.
    func firstRow(ofSectionAfter id: String?, step: Int) -> QuickSearchRow? {
        guard !groups.isEmpty else { return nil }
        let current = id.flatMap { id in groups.firstIndex { $0.rows.contains { $0.id == id } } }
        let next: Int
        if let current {
            next = ((current + step) % groups.count + groups.count) % groups.count
        } else {
            next = step >= 0 ? 0 : groups.count - 1
        }
        return groups[next].rows.first
    }
}

// MARK: - Recent searches

/// The last searches that led somewhere, kept on this Mac.
struct QuickSearchRecents {
    static let key = "QuickSearchRecentSearches"
    static let limit = 8

    let defaults: UserDefaults

    var all: [String] { defaults.stringArray(forKey: Self.key) ?? [] }

    func add(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= QuickSearchQuery.minimumLength else { return }
        let kept = all.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        defaults.set(Array(([text] + kept).prefix(Self.limit)), forKey: Self.key)
    }

    func clear() { defaults.removeObject(forKey: Self.key) }
}
