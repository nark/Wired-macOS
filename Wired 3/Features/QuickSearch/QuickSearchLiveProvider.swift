//
//  QuickSearchLiveProvider.swift
//  Wired 3
//
//  Search Everywhere over the app itself: favorites and open connections, the people online,
//  the chats and their history kept on this Mac, the private messages, and the boards and files
//  each connected server searches when the account may.
//

import Foundation
import SwiftData
import WiredSwift

@MainActor
final class QuickSearchLiveProvider: QuickSearchProvider {
    /// A server that does not answer in that time is left out of this search.
    static let serverTimeout: Duration = .seconds(20)
    /// The history is long: only the most recent lines found are kept.
    static let historyLimit = 200

    let controller: ConnectionController
    let container: ModelContainer?

    init(controller: ConnectionController, container: ModelContainer?) {
        self.controller = controller
        self.container = container
    }

    private var connected: [ConnectionRuntime] {
        controller.runtimeStores.filter { $0.status == .connected }
    }

    func name(of runtime: ConnectionRuntime) -> String {
        if let configuration = controller.configuration(for: runtime.id), !configuration.name.isEmpty {
            return configuration.name
        }
        if let name = runtime.serverInfo?.serverName, !name.isEmpty { return name }
        return controller.temporaryConnection(for: runtime.id)?.name ?? runtime.connection?.url?.hostname ?? "Server"
    }

    func servers() -> [QuickSearchServer] {
        connected.map { runtime in
            QuickSearchServer(id: runtime.id, name: name(of: runtime),
                              remoteSections: QuickSearchServer.remoteSections(granted: runtime.hasPrivilege))
        }
    }

    func localResults(for query: QuickSearchQuery) -> [QuickSearchResult] {
        servers(query) + people(query) + chats(query) + messages(query) + keptMessages(query)
    }

    // MARK: - Servers

    private func bookmarks() -> [Bookmark] {
        guard let context = container?.mainContext else { return [] }
        return (try? context.fetch(FetchDescriptor<Bookmark>(sortBy: [SortDescriptor(\.name)]))) ?? []
    }

    private func servers(_ query: QuickSearchQuery) -> [QuickSearchResult] {
        var results: [QuickSearchResult] = []
        var seen = Set<UUID>()
        for bookmark in bookmarks() {
            seen.insert(bookmark.id)
            let runtime = controller.runtime(for: bookmark.id)
            let isConnected = runtime?.status == .connected
            let serverName = runtime?.serverInfo?.serverName ?? ""
            guard let score = QuickSearchMatcher.score(title: bookmark.name, others: [bookmark.hostname, serverName], query) else { continue }
            results.append(QuickSearchResult(
                section: .servers, serverID: bookmark.id, serverName: bookmark.name, title: bookmark.name.isEmpty ? bookmark.hostname : bookmark.name,
                subtitle: Self.serverSubtitle(hostname: bookmark.hostname, connected: isConnected, favorite: true),
                score: score + (isConnected ? 20 : 0),
                target: .server(id: bookmark.id, isConnected: isConnected, hostname: bookmark.hostname, login: bookmark.login),
                key: bookmark.id.uuidString))
        }
        // Connections that are not favorites.
        for runtime in controller.runtimeStores where !seen.contains(runtime.id) {
            let name = name(of: runtime)
            let hostname = runtime.connection?.url?.hostname ?? controller.temporaryConnection(for: runtime.id)?.hostname ?? ""
            guard let score = QuickSearchMatcher.score(title: name, others: [hostname], query) else { continue }
            let isConnected = runtime.status == .connected
            results.append(QuickSearchResult(
                section: .servers, serverID: runtime.id, serverName: name, title: name,
                subtitle: Self.serverSubtitle(hostname: hostname, connected: isConnected, favorite: false),
                score: score + (isConnected ? 20 : 0),
                target: .server(id: runtime.id, isConnected: isConnected, hostname: hostname,
                                login: runtime.connection?.url?.login ?? ""),
                key: runtime.id.uuidString))
        }
        return results
    }

    private static func serverSubtitle(hostname: String, connected: Bool, favorite: Bool) -> String {
        var parts = [hostname]
        if connected { parts.append(String(localized: "Connected")) }
        if favorite { parts.append(String(localized: "quicksearch.favorite", defaultValue: "Favorite")) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - People

    private func people(_ query: QuickSearchQuery) -> [QuickSearchResult] {
        var results: [QuickSearchResult] = []
        for runtime in connected {
            let serverName = name(of: runtime)
            var seen = Set<UInt32>()
            // Those of linked servers cannot be written to.
            let users = runtime.peopleHere
            for user in users where user.id != runtime.userID && !runtime.isHidden(user) && seen.insert(user.id).inserted {
                let status = user.status ?? ""
                guard let score = QuickSearchMatcher.score(title: user.nick, others: [status, user.login], query) else { continue }
                results.append(QuickSearchResult(
                    section: .people, serverID: runtime.id, serverName: serverName, title: user.nick,
                    subtitle: status.isEmpty ? serverName : status,
                    score: score,
                    target: .person(connectionID: runtime.id, userID: user.id, nick: user.nick, status: status,
                                    login: user.login, icon: user.icon, idle: user.idle),
                    key: "\(user.id)"))
            }
        }
        return results
    }

    // MARK: - Chats

    private func chats(_ query: QuickSearchQuery) -> [QuickSearchResult] {
        var results: [QuickSearchResult] = []
        /// The lines already found in a chat on screen: the history holds them too.
        var liveLines = Set<String>()
        var connectedKeys: [String: ConnectionRuntime] = [:]

        for runtime in connected {
            let serverName = name(of: runtime)
            let historyKey = runtime.historyKey
            if let historyKey { connectedKeys[historyKey] = runtime }
            for chat in runtime.chats + runtime.private_chats {
                if let score = QuickSearchMatcher.score(title: chat.fullName, others: [chat.topic?.topic ?? ""], query) {
                    results.append(QuickSearchResult(
                        section: .chats, serverID: runtime.id, serverName: serverName, title: chat.fullName,
                        subtitle: chat.topic?.topic ?? serverName, score: score + 100,
                        target: .chat(connectionID: runtime.id, chatID: chat.id, isPrivate: chat.isPrivate,
                                      topic: chat.topic?.topic, userCount: chat.users.count),
                        key: "chat-\(chat.id)"))
                }
                for event in chat.messages where event.type == .say || event.type == .me {
                    let text = event.text.withSharedItemsByTitle
                    guard let score = QuickSearchMatcher.score(title: text, others: [event.user.nick], query) else { continue }
                    liveLines.insert(Self.lineSignature(historyKey, chat.id, event.date, event.text))
                    guard !event.isHidden else { continue }
                    let line = QuickSearchResult.ChatLine(
                        connectionID: runtime.id, historyKey: historyKey, chatID: chat.id, chatName: chat.fullName,
                        liveMessageID: event.id, nick: event.user.name, text: text, date: event.date)
                    results.append(Self.lineResult(line, serverID: runtime.id, serverName: serverName, score: score, query: query))
                }
            }
        }

        for stored in history(matching: query) {
            guard !Self.isHidden(stored) else { continue }
            guard !liveLines.contains(Self.lineSignature(stored.connectionKey, stored.chatID, stored.date, stored.text)) else { continue }
            let text = stored.text.withSharedItemsByTitle
            guard let score = QuickSearchMatcher.score(title: text, others: [stored.senderNick], query) else { continue }
            let runtime = connectedKeys[stored.connectionKey]
            let bookmark = runtime == nil ? bookmark(forHistoryKey: stored.connectionKey) : nil
            let serverID = runtime?.id ?? bookmark?.id
            let serverName = runtime.map(name(of:)) ?? bookmark?.name ?? Self.hostname(ofHistoryKey: stored.connectionKey)
            let line = QuickSearchResult.ChatLine(
                connectionID: runtime?.id, historyKey: stored.connectionKey, chatID: stored.chatID, chatName: stored.chatName,
                storedID: stored.eventID, dayKey: stored.dayKey, nick: stored.senderName, text: text, date: stored.date)
            results.append(Self.lineResult(line, serverID: serverID, serverName: serverName, score: score, query: query))
        }
        return results
    }

    private static func lineResult(_ line: QuickSearchResult.ChatLine, serverID: UUID?, serverName: String,
                                   score: Int, query: QuickSearchQuery) -> QuickSearchResult {
        QuickSearchResult(
            section: .chats, serverID: serverID, serverName: serverName, title: line.nick,
            subtitle: line.chatName, excerpt: QuickSearchMatcher.excerpt(of: line.text, query),
            date: line.date, score: score,
            target: .chatLine(line),
            key: (line.liveMessageID ?? line.storedID)?.uuidString ?? "\(line.chatID)-\(line.date.timeIntervalSince1970)")
    }

    /// The same line, on screen and in the history: they are not the same objects.
    private static func lineSignature(_ key: String?, _ chatID: UInt32, _ date: Date, _ text: String) -> String {
        "\(key ?? "")|\(chatID)|\(Int(date.timeIntervalSince1970))|\(text)"
    }

    private static func isHidden(_ stored: StoredChatMessage) -> Bool {
        !stored.isFromCurrentUser && HiddenPeopleStore.shared.hides(nick: stored.senderNick, origin: stored.senderOrigin, onConnection: stored.connectionKey)
    }

    private static func isHidden(_ conversation: StoredPrivateConversation) -> Bool {
        conversation.participantNick.map {
            HiddenPeopleStore.shared.hides(nick: $0, login: conversation.participantLogin, onConnection: conversation.connectionKey)
        } ?? false
    }

    private func history(matching query: QuickSearchQuery) -> [StoredChatMessage] {
        guard let context = container?.mainContext, let first = query.tokens.max(by: { $0.count < $1.count }) else { return [] }
        var descriptor = FetchDescriptor<StoredChatMessage>(
            predicate: #Predicate<StoredChatMessage> { stored in
                stored.text.localizedStandardContains(first) || stored.senderNick.localizedStandardContains(first)
            },
            sortBy: [SortDescriptor(\StoredChatMessage.date, order: .reverse)]
        )
        descriptor.fetchLimit = Self.historyLimit
        return (try? context.fetch(descriptor)) ?? []
    }

    private func bookmark(forHistoryKey key: String) -> Bookmark? {
        bookmarks().first { "\($0.hostname.lowercased())|\($0.login.lowercased())" == key }
    }

    private static func hostname(ofHistoryKey key: String) -> String {
        String(key.split(separator: "|", maxSplits: 1).first ?? Substring(key))
    }

    /// The lines around one, for the preview.
    func context(of line: QuickSearchResult.ChatLine, around count: Int = 3) -> [QuickSearchResult.ChatLine] {
        if let connectionID = line.connectionID, let liveID = line.liveMessageID,
           let chat = controller.runtime(for: connectionID)?.chat(withID: line.chatID),
           case let messages = chat.visibleMessages, let index = messages.lastIndex(where: { $0.id == liveID }) {
            let lower = max(index - count * 3, 0), upper = min(index + count * 3, messages.count - 1)
            let said = messages[lower...upper].filter { $0.type == .say || $0.type == .me }
            guard let found = said.firstIndex(where: { $0.id == liveID }) else { return [line] }
            let shown = said[max(found - count, said.startIndex)...min(found + count, said.endIndex - 1)]
            return shown.map { event in
                QuickSearchResult.ChatLine(connectionID: connectionID, chatID: chat.id, chatName: chat.fullName, liveMessageID: event.id,
                                           nick: event.user.name, text: event.text.withSharedItemsByTitle, date: event.date)
            }
        }
        guard let key = line.historyKey, let context = container?.mainContext else { return [line] }
        let chatID = line.chatID
        let from = line.date.addingTimeInterval(-3600), to = line.date.addingTimeInterval(3600)
        let descriptor = FetchDescriptor<StoredChatMessage>(
            predicate: #Predicate<StoredChatMessage> { stored in
                stored.connectionKey == key && stored.chatID == chatID && stored.date >= from && stored.date <= to
            },
            sortBy: [SortDescriptor(\StoredChatMessage.date)]
        )
        let around = ((try? context.fetch(descriptor)) ?? []).filter { ($0.type == 0 || $0.type == 1) && !Self.isHidden($0) }
        guard let index = around.firstIndex(where: { $0.eventID == line.storedID }) else { return [line] }
        let lower = max(index - count, 0), upper = min(index + count, around.count - 1)
        return around[lower...upper].map { stored in
            QuickSearchResult.ChatLine(historyKey: key, chatID: chatID, chatName: stored.chatName, storedID: stored.eventID,
                                       dayKey: stored.dayKey, nick: stored.senderName, text: stored.text.withSharedItemsByTitle,
                                       date: stored.date)
        }
    }

    // MARK: - Messages

    /// The private messages this Mac keeps for the favorites that are not connected now: those of a
    /// connected server are searched in its open conversations.
    private func keptMessages(_ query: QuickSearchQuery) -> [QuickSearchResult] {
        guard let context = container?.mainContext, let longest = query.tokens.max(by: { $0.count < $1.count }) else { return [] }
        let connectedKeys = Set(connected.compactMap(\.historyKey))
        var favorites: [String: Bookmark] = [:]
        for bookmark in bookmarks() {
            let key = "\(bookmark.hostname.lowercased())|\(bookmark.login.lowercased())"
            if !connectedKeys.contains(key), favorites[key] == nil { favorites[key] = bookmark }
        }
        guard !favorites.isEmpty else { return [] }

        var results: [QuickSearchResult] = []
        let conversations = (try? context.fetch(FetchDescriptor<StoredPrivateConversation>())) ?? []
        for conversation in conversations {
            guard let bookmark = favorites[conversation.connectionKey], !Self.isHidden(conversation),
                  let score = QuickSearchMatcher.score(title: conversation.title, others: [conversation.participantNick ?? ""], query)
            else { continue }
            let last = conversation.messages.max { $0.date < $1.date }
            results.append(QuickSearchResult(
                section: .messages, serverID: bookmark.id, serverName: bookmark.name, title: conversation.title,
                subtitle: bookmark.name, excerpt: last.map { QuickSearchMatcher.excerpt(of: $0.text.withSharedItemsByTitle, query) },
                date: last?.date, score: score + 100,
                target: .conversation(connectionID: bookmark.id, conversationID: conversation.conversationID, messageID: nil,
                                      nick: conversation.participantNick ?? conversation.title, text: ""),
                key: conversation.conversationID.uuidString))
        }

        var descriptor = FetchDescriptor<StoredPrivateMessage>(
            predicate: #Predicate<StoredPrivateMessage> { stored in
                stored.text.localizedStandardContains(longest) || stored.senderNick.localizedStandardContains(longest)
            },
            sortBy: [SortDescriptor(\StoredPrivateMessage.date, order: .reverse)]
        )
        descriptor.fetchLimit = Self.historyLimit
        for message in (try? context.fetch(descriptor)) ?? [] {
            guard let conversation = message.conversation, let bookmark = favorites[conversation.connectionKey], !Self.isHidden(conversation) else { continue }
            let text = message.text.withSharedItemsByTitle
            guard let score = QuickSearchMatcher.score(title: text, others: [message.senderNick], query) else { continue }
            results.append(QuickSearchResult(
                section: .messages, serverID: bookmark.id, serverName: bookmark.name, title: message.senderNick,
                subtitle: conversation.title, excerpt: QuickSearchMatcher.excerpt(of: text, query),
                date: message.date, score: score,
                target: .conversation(connectionID: bookmark.id, conversationID: conversation.conversationID,
                                      messageID: message.eventID, nick: message.senderNick, text: text),
                key: message.eventID.uuidString))
        }
        return results
    }

    private func messages(_ query: QuickSearchQuery) -> [QuickSearchResult] {
        var results: [QuickSearchResult] = []
        for runtime in connected {
            let serverName = name(of: runtime)
            for conversation in runtime.messageConversations where !conversation.isHidden {
                if let score = QuickSearchMatcher.score(title: conversation.title, others: [conversation.participantNick ?? ""], query) {
                    let last = conversation.messages.last
                    results.append(QuickSearchResult(
                        section: .messages, serverID: runtime.id, serverName: serverName, title: conversation.title,
                        subtitle: serverName, excerpt: last.map { QuickSearchMatcher.excerpt(of: $0.text.withSharedItemsByTitle, query) },
                        date: last?.date, score: score + 100,
                        target: .conversation(connectionID: runtime.id, conversationID: conversation.id, messageID: nil,
                                              nick: conversation.participantNick ?? conversation.title, text: ""),
                        key: conversation.id.uuidString))
                }
                for message in conversation.messages {
                    let text = message.text.withSharedItemsByTitle
                    guard let score = QuickSearchMatcher.score(title: text, others: [message.senderNick], query) else { continue }
                    results.append(QuickSearchResult(
                        section: .messages, serverID: runtime.id, serverName: serverName, title: message.senderNick,
                        subtitle: conversation.title, excerpt: QuickSearchMatcher.excerpt(of: text, query),
                        date: message.date, score: score,
                        target: .conversation(connectionID: runtime.id, conversationID: conversation.id, messageID: message.id,
                                              nick: message.senderNick, text: text),
                        key: message.id.uuidString))
                }
            }
        }
        return results
    }

    // MARK: - Boards and files, asked of the servers

    func remoteResults(_ section: QuickSearchSection, of server: QuickSearchServer,
                       for query: QuickSearchQuery) async throws -> [QuickSearchResult] {
        guard let runtime = controller.runtime(for: server.id), runtime.status == .connected,
              let connection = runtime.connection as? AsyncConnection else { return [] }
        return try await withThrowingTaskGroup(of: [QuickSearchResult]?.self) { group in
            group.addTask { @MainActor in
                switch section {
                case .boards: return try await self.boards(query, server: server, connection: connection)
                case .files: return try await self.files(query, server: server, connection: connection)
                default: return []
                }
            }
            group.addTask {
                try await Task.sleep(for: Self.serverTimeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let results = first else { return [] }
            return results
        }
    }

    private func boards(_ query: QuickSearchQuery, server: QuickSearchServer,
                        connection: AsyncConnection) async throws -> [QuickSearchResult] {
        let message = P7Message(withName: "wired.board.search", spec: spec)
        message.addParameter(field: "wired.board.query", value: query.text)
        var results: [QuickSearchResult] = []
        for try await response in try connection.sendAndWaitMany(message) {
            try Task.checkCancellation()
            guard response.name == "wired.board.search_list", let found = BoardSearchResult(response),
                  controller.runtime(for: server.id)?.isHidden(found) != true else { continue }
            let score = QuickSearchMatcher.score(title: found.subject, others: [found.snippet, found.nick], query) ?? 300
            results.append(QuickSearchResult(
                section: .boards, serverID: server.id, serverName: server.name, title: found.subject,
                subtitle: found.boardPath, excerpt: found.snippet.isEmpty ? nil : QuickSearchMatcher.excerpt(of: found.snippet, query),
                date: found.editDate ?? found.postDate, score: score,
                target: .boardPost(connectionID: server.id, boardPath: found.boardPath, threadUUID: found.threadUUID,
                                   postUUID: found.postUUID, nick: found.nick, snippet: found.snippet),
                key: found.id))
        }
        return results
    }

    private func files(_ query: QuickSearchQuery, server: QuickSearchServer,
                       connection: AsyncConnection) async throws -> [QuickSearchResult] {
        var results: [QuickSearchResult] = []
        for try await item in FileService().searchFiles(query: query.text, in: nil, connection: connection) {
            try Task.checkCancellation()
            let score = QuickSearchMatcher.score(title: item.name, others: [item.path], query) ?? 300
            results.append(QuickSearchResult(
                section: .files, serverID: server.id, serverName: server.name, title: item.name,
                subtitle: (item.path as NSString).deletingLastPathComponent,
                date: item.modificationDate, score: score,
                target: .file(connectionID: server.id, item: item),
                key: item.path))
            if results.count >= QuickSearchResultSet.limitPerServer * 2 { break }
        }
        return results
    }
}
