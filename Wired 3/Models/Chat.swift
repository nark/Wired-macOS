//
//  Chat.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 25/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI

@Observable
@MainActor
final class Chat: Identifiable {
    let id: UInt32
    var name: String
    var isPrivate: Bool
    var topic: Topic?
    var joined = false

    /// The linked server it comes from; nil for a chat of this one.
    var origin: String?
    /// False while that server is away.
    var isAvailable = true
    var isWritable = true
    /// For a chat of this server: those that read it too.
    var sharedWith: [String] = []
    @ObservationIgnored var quietUntil = Date.distantPast

    var users: [User] = []
    var messages: [ChatEvent] = []
    var typingUsersByID: [UInt32: Date] = [:]

    /// Reserved for future local history persistence.
    /// When true, older messages exist on disk that haven't been loaded into `messages` yet.
    /// Always false in the current in-memory model.
    var hasMoreHistory: Bool = false

    /// Some of the messages are from people the user hides.
    var hasHiddenMessages = false
    /// What is shown of the messages.
    var visibleMessages: [ChatEvent] { hasHiddenMessages ? messages.filter { !$0.isHidden } : messages }

    var unreadMessagesCount: Int = 0
    var unreadReactionCount: Int = 0
    /// Among the unread messages, those that name the user.
    var unreadMentionsCount: Int = 0
    /// What the counts are made of, with what is hidden: it counts once it is shown again.
    @ObservationIgnored private var unread: [ChatEvent] = []
    @ObservationIgnored private var unreadReactionNicks: [String] = []
    private var unseenMentions: [ChatEvent] = []
    /// Messages that name the user and have not been on screen yet, the oldest first.
    var mentionsToSee: [UUID] { unseenMentions.filter { !$0.isHidden }.map(\.id) }
    /// Asked for by a notification.
    var messageToShow: UUID?

    func addMentionToSee(_ message: ChatEvent) {
        unseenMentions = (unseenMentions + [message]).suffix(99)
    }

    func hasSeenMention(_ id: UUID) {
        if unseenMentions.contains(where: { $0.id == id }) { unseenMentions.removeAll { $0.id == id } }
    }

    func addUnread(_ message: ChatEvent) {
        unread.append(message)
        guard !message.isHidden else { return }
        unreadMessagesCount += 1
        if message.mentionedNick != nil { unreadMentionsCount += 1 }
    }

    func addUnreadReaction(by nick: String, isHidden: Bool) {
        unreadReactionNicks.append(nick)
        if !isHidden { unreadReactionCount += 1 }
    }

    func removeUnreadReaction(by nick: String, isHidden: Bool) {
        if let index = unreadReactionNicks.lastIndex(of: nick) { unreadReactionNicks.remove(at: index) }
        if !isHidden, unreadReactionCount > 0 { unreadReactionCount -= 1 }
    }

    /// What was shown is read. What was not is still to be.
    func markRead(isHidden: (String) -> Bool) {
        unread.removeAll { !$0.isHidden }
        unreadReactionNicks.removeAll { !isHidden($0) }
        unreadMessagesCount = 0
        unreadReactionCount = 0
        unreadMentionsCount = 0
    }

    /// Counts again after somebody was hidden or shown.
    func countUnread(isHidden: (String) -> Bool) {
        let visible = unread.filter { !$0.isHidden }
        unreadMessagesCount = visible.count
        unreadMentionsCount = visible.reduce(0) { $0 + ($1.mentionedNick == nil ? 0 : 1) }
        unreadReactionCount = unreadReactionNicks.reduce(0) { $0 + (isHidden($1) ? 0 : 1) }
    }

    var totalUnreadCount: Int {
        unreadMessagesCount + unreadReactionCount
    }

    init(id: UInt32, name: String, isPrivate: Bool = false) {
        self.id = id
        self.name = name
        self.isPrivate = isPrivate
    }
}

extension ChatEvent {
    var reactionNotificationSubject: String {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.isEmpty {
            return "a message from \(user.name)"
        }

        let preview = trimmedText.count > 80
            ? "\(trimmedText.prefix(77))..."
            : trimmedText
        return "\"\(preview)\""
    }

    func matchesSearch(_ rawQuery: String) -> Bool {
        let query = rawQuery.trimmedChatSearchQuery
        guard !query.isEmpty else { return true }

        return user.nick.localizedStandardContains(query)
            || text.localizedStandardContains(query)
    }

    var searchPreviewText: String {
        let trimmedText = text.withSharedItemsByTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty {
            // An action reads "Marc is downloading": without the nick it has no subject.
            return type == .me ? "\(user.nick) \(trimmedText)" : trimmedText
        }

        return user.nick
    }
}

extension Chat {
    var activeTypingUserIDs: [UInt32] {
        typingUsersByID
            .filter { $0.value > .now }
            .keys
            .sorted()
    }

    var activeTypingUsers: [User] {
        activeTypingUserIDs.compactMap { userID in
            users.first(where: { $0.id == userID })
        }
    }

    var primaryTypingUser: User? {
        activeTypingUsers.first
    }

    func setTyping(userID: UInt32, expiresAt: Date) {
        typingUsersByID[userID] = expiresAt
    }

    func clearTyping(userID: UInt32) {
        typingUsersByID.removeValue(forKey: userID)
    }

    func clearAllTyping() {
        typingUsersByID.removeAll()
    }

    func removeExpiredTypingUsers(referenceDate: Date = .now) {
        typingUsersByID = typingUsersByID.filter { $0.value > referenceDate }
    }

    var typingIndicatorText: String? {
        let names = activeTypingUserIDs.map { userID in
            users.first(where: { $0.id == userID })?.name ?? "User"
        }

        guard !names.isEmpty else { return nil }

        switch names.count {
        case 1:
            return "\(names[0]) is typing..."
        case 2:
            return "\(names[0]) and \(names[1]) are typing..."
        default:
            return "Several users are typing..."
        }
    }

    func matchesSearch(_ rawQuery: String) -> Bool {
        let query = rawQuery.trimmedChatSearchQuery
        guard !query.isEmpty else { return true }

        if name.localizedStandardContains(query) {
            return true
        }

        if let topic {
            if topic.topic.localizedStandardContains(query) || topic.nick.localizedStandardContains(query) {
                return true
            }
        }

        return visibleMessages.contains { $0.matchesSearch(query) }
    }

    func filteredMessages(matching rawQuery: String) -> [ChatEvent] {
        let query = rawQuery.trimmedChatSearchQuery
        guard !query.isEmpty else { return visibleMessages }

        return visibleMessages.filter { $0.matchesSearch(query) }
    }

    func previewText(matching rawQuery: String) -> String? {
        let query = rawQuery.trimmedChatSearchQuery
        guard !query.isEmpty else {
            return visibleMessages.last?.searchPreviewText ?? topic?.topic
        }

        if let matchingMessage = visibleMessages.last(where: { $0.matchesSearch(query) }) {
            return matchingMessage.searchPreviewText
        }

        if let topic, topic.topic.localizedStandardContains(query) || topic.nick.localizedStandardContains(query) {
            let trimmedTopic = topic.topic.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedTopic.isEmpty ? topic.nick : trimmedTopic
        }

        return nil
    }
}

private extension String {
    var trimmedChatSearchQuery: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
