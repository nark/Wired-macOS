//
//  ConnectionRuntime.swift
//  Wired-macOS
//
//  Created by Rafaël Warnault on 19/12/2025.
//  Copyright © 2025 Read-Write. All rights reserved.
//

import SwiftUI
import SwiftData
import WiredSwift
import UniformTypeIdentifiers
import CryptoKit

/// Snapshot of the Wired protocol versions seen on a connection.
///
/// Both sides exchange their full spec via `p7.compatibility_check.specification`
/// when the versions differ; the resulting diff (`messagesUnknownToRemote`
/// etc.) lets the UI surface what is unsupported on either side without
/// blocking the session.
struct ProtocolVersionInfo: Equatable {
    let localVersion: String
    let remoteVersion: String
    let messagesUnknownToRemote: Int
    let messagesUnknownToLocal: Int
    let fieldsUnknownToRemote: Int
    let fieldsUnknownToLocal: Int

    var hasMismatch: Bool { localVersion != remoteVersion }

    /// `true` if the spec exchange happened and surfaced concrete spec
    /// items the peer doesn't know about — useful for "feature X may not
    /// be available" hints in the UI.
    var hasSpecDrift: Bool {
        messagesUnknownToRemote + messagesUnknownToLocal +
        fieldsUnknownToRemote + fieldsUnknownToLocal > 0
    }
}

struct ChatInvitation: Equatable {
    let chatID: UInt32
    let inviterUserID: UInt32
    let inviterNick: String?
}

private extension String {
    func resolvingDraftAttachmentReferences(using mapping: [String: String]) -> String {
        var resolved = self

        for (draftID, attachmentID) in mapping {
            resolved = resolved.replacingOccurrences(
                of: "attachment://draft/\(draftID)",
                with: "attachment://\(attachmentID.lowercased())"
            )
        }

        let unresolvedPattern = #"!?\[[^\]]*\]\(attachment://draft/[0-9a-fA-F\-]+\)"#
        if let regex = try? NSRegularExpression(pattern: unresolvedPattern) {
            let range = NSRange(resolved.startIndex..<resolved.endIndex, in: resolved)
            resolved = regex.stringByReplacingMatches(in: resolved, options: [], range: range, withTemplate: "")
        }

        return resolved
    }

    func removingUnboundAttachmentReferences(allowedAttachmentIDs: Set<String>) -> String {
        let pattern = #"!?\[[^\]]*\]\(attachment://([0-9a-fA-F\-]+)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return self }

        let source = self
        let matches = regex.matches(in: source, options: [], range: NSRange(source.startIndex..<source.endIndex, in: source)).reversed()
        var result = source

        for match in matches {
            guard match.numberOfRanges >= 2,
                  let fullRange = Range(match.range(at: 0), in: result),
                  let idRange = Range(match.range(at: 1), in: source) else {
                continue
            }

            let attachmentID = String(source[idRange]).lowercased()
            guard !allowedAttachmentIDs.contains(attachmentID) else { continue }
            result.removeSubrange(fullRange)
        }

        return result
    }
}

struct PendingBoardPostScrollTarget: Equatable {
    let threadUUID: String
    let postUUID: String
}

struct BanListEntry: Identifiable, Hashable {
    let ipPattern: String
    let expirationDate: Date?

    var id: String {
        let timestamp = expirationDate?.timeIntervalSince1970 ?? -1
        return "\(ipPattern)|\(timestamp)"
    }
}

struct ModerationNotice: Identifiable, Equatable {
    let id: UUID
    let title: String
    let message: String

    init(id: UUID = UUID(), title: String, message: String) {
        self.id = id
        self.title = title
        self.message = message
    }
}

enum MessageConversationKind {
    case direct
    case broadcast
}

// MARK: - Chat Commands

enum ChatCommand: String, CaseIterable {
    case me        = "/me"
    case nick      = "/nick"
    case status    = "/status"
    case topic     = "/topic"
    case broadcast = "/broadcast"
    case stats     = "/stats"
    case clear     = "/clear"
    case afk       = "/afk"
    case help      = "/help"

    /// Short argument placeholder shown in autocomplete (empty if no argument)
    var hint: String {
        switch self {
        case .me:        return "<action>"
        case .nick:      return "<new_nick>"
        case .status:    return "<new_status>"
        case .topic:     return "<new_topic>"
        case .broadcast: return "<message>"
        case .afk:       return ""
        case .stats:     return ""
        case .clear:     return ""
        case .help:      return ""
        }
    }

    /// One-line description used in /help and autocomplete
    var usage: String {
        switch self {
        case .me:        return "Send a third-person action message"
        case .nick:      return "Change your display name"
        case .status:    return "Update your status message"
        case .topic:     return "Set the chat topic"
        case .broadcast: return "Send a broadcast message to all users"
        case .afk:       return "Set away-from-keyboard status"
        case .stats:     return "Show server statistics"
        case .clear:     return "Clear the chat view"
        case .help:      return "Show available commands"
        }
    }

    /// Commands answered on this Mac: nothing goes to the server, nobody else sees the answer.
    var isLocal: Bool {
        switch self {
        case .clear, .help, .stats: return true
        default: return false
        }
    }

    /// The command a line of chat starts with, if any.
    static func parse(_ text: String) -> ChatCommand? {
        guard let first = text.split(separator: " ", maxSplits: 1).first else { return nil }
        return ChatCommand(rawValue: String(first))
    }

    /// The answer to `/help`: one line per command.
    static var helpText: String {
        let lines = allCases.map { c -> String in
            let h = c.hint.isEmpty ? "" : " \(c.hint)"
            return "\(c.rawValue)\(h) — \(c.usage)"
        }
        return ([NSLocalizedString("Chat commands:", comment: "")] + lines).joined(separator: "\n")
    }

    /// The answer to `/stats`, from the server information the client already holds.
    static func statsText<C: BinaryInteger, S: BinaryInteger>(
        serverName: String,
        serverVersion: String,
        filesCount: C,
        filesSize: S,
        startTime: Date,
        now: Date = Date()
    ) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: filesSize), countStyle: .file)
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        let uptime = formatter.string(from: max(0, now.timeIntervalSince(startTime))) ?? ""
        return [
            "\(serverName) (\(serverVersion))",
            String(format: NSLocalizedString("Uptime: %@", comment: ""), uptime),
            String(format: NSLocalizedString("Files: %@ (%@)", comment: ""), "\(filesCount)", size)
        ].joined(separator: "\n")
    }
}

@Observable
@MainActor
final class MessageEvent: Identifiable {
    let id: UUID
    let senderNick: String
    let senderUserID: UInt32?
    let senderIcon: Data?
    let text: String
    let date: Date
    let isFromCurrentUser: Bool
    let attachments: [ChatAttachmentDescriptor]

    @ObservationIgnored private var imageURLCacheResolved = false
    @ObservationIgnored private var cachedImageURL: URL?

    var cachedPrimaryHTTPImageURL: URL? {
        if !imageURLCacheResolved {
            imageURLCacheResolved = true
            cachedImageURL = text.detectedHTTPImageURLs().first
        }
        return cachedImageURL
    }

    init(
        id: UUID = UUID(),
        senderNick: String,
        senderUserID: UInt32?,
        senderIcon: Data?,
        text: String,
        date: Date = Date(),
        isFromCurrentUser: Bool,
        attachments: [ChatAttachmentDescriptor] = []
    ) {
        self.id = id
        self.senderNick = senderNick
        self.senderUserID = senderUserID
        self.senderIcon = senderIcon
        self.text = text
        self.date = date
        self.isFromCurrentUser = isFromCurrentUser
        self.attachments = attachments
    }
}

@Observable
@MainActor
final class MessageConversation: Identifiable {
    private struct SearchCacheEntry {
        let query: String
        let messageCount: Int
        let lastMessageID: UUID?
        let title: String
        let participantNick: String?
        let matches: Bool
        let matchingMessages: [MessageEvent]
        let previewText: String?
    }

    let id: UUID
    let kind: MessageConversationKind
    var title: String
    var participantNick: String?
    var participantUserID: UInt32?
    /// The account a direct conversation is with. "guest" is shared by everyone who has none: it
    /// identifies nobody and is never kept here, wherever it comes from.
    var participantLogin: String? {
        get { account }
        set { account = Self.identifyingLogin(newValue) }
    }
    private var account: String?
    var messages: [MessageEvent] = []
    var unreadMessagesCount: Int = 0
    /// Asked for by Search Everywhere: the conversation brings it into view.
    var messageToShow: UUID?
    /// With somebody the user hides: kept, but neither shown nor counted.
    var isHidden = false
    @ObservationIgnored private var searchCache: SearchCacheEntry?

    var lastMessageDate: Date? {
        messages.last?.date
    }

    init(
        id: UUID = UUID(),
        kind: MessageConversationKind,
        title: String,
        participantNick: String? = nil,
        participantUserID: UInt32? = nil,
        participantLogin: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.participantNick = participantNick
        self.participantUserID = participantUserID
        account = Self.identifyingLogin(participantLogin)
    }
}

extension MessageConversation {
    /// The login, if it tells who someone is.
    static func identifyingLogin(_ login: String?) -> String? {
        guard let login, !login.isEmpty, login.caseInsensitiveCompare("guest") != .orderedSame else { return nil }
        return login
    }
}

/// Whether the person a conversation is with is connected.
enum CorrespondentPresence: Equatable {
    case connected(userID: UInt32)
    case absent
    /// Not known yet, or impossible to know: the application claims nothing.
    case unknown
}

extension MessageEvent {
    func matchesSearch(_ rawQuery: String) -> Bool {
        let query = rawQuery.trimmedMessageSearchQuery
        guard !query.isEmpty else { return true }

        return senderNick.localizedStandardContains(query)
            || text.localizedStandardContains(query)
    }
}

extension MessageConversation {
    func matchesSearch(_ rawQuery: String) -> Bool {
        searchCacheEntry(for: rawQuery).matches
    }

    func filteredMessages(matching rawQuery: String) -> [MessageEvent] {
        searchCacheEntry(for: rawQuery).matchingMessages
    }

    func previewText(matching rawQuery: String) -> String? {
        searchCacheEntry(for: rawQuery).previewText
    }

    private func matchesMetadata(_ query: String) -> Bool {
        if title.localizedStandardContains(query) {
            return true
        }

        if let participantNick, participantNick.localizedStandardContains(query) {
            return true
        }

        return false
    }

    private func searchCacheEntry(for rawQuery: String) -> SearchCacheEntry {
        let query = rawQuery.trimmedMessageSearchQuery
        let lastMessageID = messages.last?.id

        if let searchCache,
           searchCache.query == query,
           searchCache.messageCount == messages.count,
           searchCache.lastMessageID == lastMessageID,
           searchCache.title == title,
           searchCache.participantNick == participantNick {
            return searchCache
        }

        let entry: SearchCacheEntry
        if query.isEmpty {
            entry = SearchCacheEntry(
                query: query,
                messageCount: messages.count,
                lastMessageID: lastMessageID,
                title: title,
                participantNick: participantNick,
                matches: true,
                matchingMessages: messages,
                previewText: messages.last?.text.withSharedItemsByTitle
            )
        } else {
            let matchingMessages = messages.filter { $0.matchesSearch(query) }
            entry = SearchCacheEntry(
                query: query,
                messageCount: messages.count,
                lastMessageID: lastMessageID,
                title: title,
                participantNick: participantNick,
                matches: matchesMetadata(query) || !matchingMessages.isEmpty,
                matchingMessages: matchingMessages,
                previewText: (matchingMessages.last?.text ?? messages.last?.text)?.withSharedItemsByTitle
            )
        }

        searchCache = entry
        return entry
    }
}

private extension String {
    var trimmedMessageSearchQuery: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// swiftlint:disable type_body_length
@Observable
@MainActor
final class ConnectionRuntime: Identifiable {
    let id: UUID
    let connectionController: ConnectionController

    var connection: Connection?

    var selectedTab: MainTab = .chats
    var selectedChatID: UInt32? = 1
    var chatDrafts: [UInt32: String] = [:]
    /// Who declined an invitation to a private chat, by chat: what Chat waits for.
    var declinedChatInvitations: [UInt32: Set<UInt32>] = [:]
    var chatDraftAttachments: [UInt32: [ChatDraftAttachment]] = [:]
    var messageDrafts: [UUID: String] = [:]
    var messageDraftAttachments: [UUID: [ChatDraftAttachment]] = [:]
    /// What the files sent from here contain, by attachment: with it, one's own file is found in what
    /// is kept, instead of being asked for again.
    @ObservationIgnored private var sentDigests: [String: String] = [:]
    var userID: UInt32 = 0
    var privileges: [String: Any] = [:]

    var status: Status = .disconnected
    var joined = false
    var lastError: Error?
    var moderationNotice: ModerationNotice?

    /// Snapshot of the Wired protocol versions negotiated for this session.
    /// Populated in `connected(_:)` from the underlying `P7Socket`. `nil`
    /// while disconnected. Used by `ServerInfoView` and `UserListRowView`
    /// to surface client/server version drift, and by the connection
    /// success toast.
    var protocolVersionInfo: ProtocolVersionInfo?
    var hasConnectionIssue: Bool = false
    var isAutoReconnectScheduled: Bool = false
    var autoReconnectAttempt: Int = 0
    var autoReconnectInterval: TimeInterval = 0
    var autoReconnectNextAttemptAt: Date?

    private let incomingTypingTimeout: TimeInterval = 6.5
    @ObservationIgnored
    private var typingCleanupTask: Task<Void, Never>?
    @ObservationIgnored
    private var activeOutgoingTypingChatIDs: Set<UInt32> = []
    private var didLoadPersistedMessages: Bool = false
    /// The questions asked in this session about the account of a user, so that nobody is asked
    /// about twice, and that a message written meanwhile waits for the answer.
    @ObservationIgnored
    private var accountQuestions: [UInt32: Task<Void, Never>] = [:]
    /// The public chats the user was in when the connection went, and is not back in yet. It is
    /// the state of this session, not the preference.
    @ObservationIgnored private(set) var chatsToJoinAgain: Set<UInt32> = []
    private var modelContext: ModelContext?

    var serverInfo: ServerInfo?
    var chats: [Chat] = []
    var private_chats: [Chat] = []

    var pendingChatInvitation: ChatInvitation?
    /// From somebody hidden, for when they are shown again.
    @ObservationIgnored var heldChatInvitation: ChatInvitation?
    /// Those the user does not want to see on this server.
    var hiddenPeople = HiddenPeople()
    /// The nicknames hidden people have now, for what only tells a nickname.
    @ObservationIgnored var hiddenNewNicks: Set<String> = []
    var pendingTopicSheet: Bool = false
    var pendingBroadcastConversation: Bool = false
    var selectedMessageConversationID: UUID?
    var messageConversations: [MessageConversation] = []
    var offlineUsers: [OfflineUser] = []

    // Boards
    var boards: [Board] = []
    @ObservationIgnored
    var boardsByPath: [String: Board] = [:]
    @ObservationIgnored
    private var pendingLocalPostUUIDByThread: [String: String] = [:]
    /// Reaction emojis that arrived while a thread's reactions weren't loaded yet.
    /// Outer key: threadUUID. Inner key: postUUID or "body" for the thread body.
    /// Applied as shake animations when `getReactions` completes for the matching post.
    @ObservationIgnored
    private var pendingReactionAnimations: [String: [String: Set<String>]] = [:]
    @ObservationIgnored
    private(set) var boardReadIDs: Set<String> = []
    /// The threads where something not read yet names the user.
    private var mentionedThreads: Set<String> = []
    /// Who named them there, when it is known: a mention goes with its author.
    private var mentionAuthors: [String: [String]] = [:]
    var allBoardThreadsLoaded: Bool = false
    var boardsLoaded: Bool = false
    var selectedBoardPath: String?
    var selectedThreadUUID: String?
    /// A post asked for from outside the boards, by a notification.
    var requestedBoardPost: BoardPostRequest?

    // Linked servers
    /// nil until the server has said them.
    var linkedServers: [LinkedServer]?
    var pendingInvitations: [PendingInvitation] = []
    @ObservationIgnored
    var linkedServersRequest = 0
    /// The invitation to show in Administration › Linked Servers, empty for the user to paste one.
    /// A secret: kept here only.
    var invitationToAccept: String?
    /// The paths of the boards that hold what linked servers share, seen since Wired opened.
    @ObservationIgnored
    var linkedRootPaths: Set<String> = []
    /// The last path of those that went, by server: one that is renamed comes back at once.
    @ObservationIgnored
    var departedRoots: [String: String] = [:]
    @ObservationIgnored
    var pendingLinkedRootRemaps: [(from: String, to: String)] = []
    @ObservationIgnored
    var refreshesOfBoards = 0
    @ObservationIgnored
    var sharedThreadsTask: Task<Void, Never>?

    /// What the user asked to talk about in a chat: shows the Chat window.
    var chatAboutItem: SharedItem?
    /// The thread selected in the forums and the file selected in the files: what the Chat
    /// command of the menu shares, for the page on screen.
    var boardsChatAboutCandidate: SharedItem?
    var filesChatAboutCandidate: SharedItem?
    /// What the section on screen can do now, from the menus: the ids of its actions, per section.
    var sectionMenuActions: [MainTab: Set<String>] = [:]
    /// An action of a section asked for from the menus, for its page to carry out.
    var menuRequest: MenuRequest?
    var selectedSmartBoardID: String?
    var boardSearchResults: [BoardSearchResult] = []
    var isSearchingBoards: Bool = false
    var boardNetworkActivityCount: Int = 0
    var pendingBoardPostScrollTarget: PendingBoardPostScrollTarget?

    var showInfos: Bool = false
    var showInfosUserID: UInt32 = 0

    let defaults = UserDefaults.standard
    private static let autoJoinPublicChatsStoragePrefix = "AutoJoinPublicChats"

    var substituteEmoji: Bool {
        defaults.bool(forKey: "SubstituteEmoji")
    }

    var totalUnreadMessages: Int {
        totalUnreadChatMessages + totalUnreadPrivateMessages
    }

    var totalUnreadBoardPosts: Int {
        boards.reduce(0) { $0 + $1.unreadPostsCount }
    }

    var totalUnreadNotifications: Int {
        totalUnreadMessages + totalUnreadBoardPosts
    }

    var totalUnreadChatMessages: Int {
        (chats + private_chats).reduce(0) { $0 + $1.totalUnreadCount }
    }

    var totalUnreadPrivateMessages: Int {
        messageConversations.reduce(0) { $0 + ($1.isHidden ? 0 : $1.unreadMessagesCount) }
    }

    var currentNick: String? {
        (chats + private_chats)
            .flatMap(\.users)
            .first(where: { $0.id == userID })?
            .nick
    }

    var isPerformingBoardNetworkActivity: Bool {
        boardNetworkActivityCount > 0
    }

    enum Status {
        case disconnected
        case connecting
        case connected
    }

    // MARK: -

    init(id: UUID, connectionController: ConnectionController) {
        self.id = id
        self.connectionController = connectionController
    }

    func attach(modelContext: ModelContext) {
        guard self.modelContext == nil else { return }
        self.modelContext = modelContext
        loadHiddenPeople()
        loadPersistedMessagesIfNeeded()
    }

    // MARK: - Connection State

    func connect() {
        lastError = nil
        moderationNotice = nil
        hasConnectionIssue = false
        privileges = [:]
        userID = 0
        serverInfo = nil
        status = .connecting
        resetAutoReconnectState()
        loadHiddenPeople()
        loadPersistedBoardReadIDs()
        loadPersistedMessagesIfNeeded()
    }

    func connected(_ connection: Connection) {
        self.connection = connection
        self.serverInfo = connection.serverInfo
        lastError = nil
        hasConnectionIssue = false
        status = .connected
        protocolVersionInfo = Self.versionInfo(from: connection)
        resetAutoReconnectState()
        startTypingCleanupTimer()

        if let info = protocolVersionInfo, info.hasMismatch {
            NotificationCenter.default.post(
                name: .wiredConnectionVersionMismatch,
                object: nil,
                userInfo: [
                    "connectionID": id,
                    "info": info
                ]
            )
        }
    }

    private static func versionInfo(from connection: Connection) -> ProtocolVersionInfo? {
        guard let local = connection.spec.protocolVersion else { return nil }
        let remote = connection.socket?.remoteVersion ?? local
        let diff = connection.socket?.compatibilityDiff
        return ProtocolVersionInfo(
            localVersion: local,
            remoteVersion: remote,
            messagesUnknownToRemote: diff?.messagesUnknownToRemote.count ?? 0,
            messagesUnknownToLocal: diff?.messagesUnknownToLocal.count ?? 0,
            fieldsUnknownToRemote: diff?.fieldsUnknownToRemote.count ?? 0,
            fieldsUnknownToLocal: diff?.fieldsUnknownToLocal.count ?? 0
        )
    }

    func disconnect(error: Error? = nil) {
        let previousStatus = status
        sendOutgoingTypingStopSignals()
        stopTypingCleanupTimer()
        clearAllTypingState()
        joined = false
        privileges = [:]
        userID = 0
        serverInfo = nil
        protocolVersionInfo = nil
        status = .disconnected
        pendingChatInvitation = nil
        heldChatInvitation = nil
        hiddenPeople.forgetEverybodyPresent()
        hiddenNewNicks = []

        if let error {
            lastError = error
            hasConnectionIssue = true
        } else if previousStatus == .connected {
            // Explicit/manual disconnect from a healthy state should not keep warning state.
            lastError = nil
            hasConnectionIssue = false
        }

        // Added to those of a return that was itself cut before its end.
        for chat in chats where chat.joined && chat.id != 1 { chatsToJoinAgain.insert(chat.id) }
        resetChats()
        resetBoards()
        linkedServers = nil
        pendingInvitations = []
        invitationToAccept = nil
        offlineUsers = []
        // The server reuses user IDs: after a reconnection they may designate someone else.
        for conversation in messageConversations { conversation.participantUserID = nil }
        accountQuestions = [:]
    }

    func setAutoReconnectState(
        isScheduled: Bool,
        attempt: Int = 0,
        interval: TimeInterval = 0,
        nextAttemptAt: Date? = nil
    ) {
        isAutoReconnectScheduled = isScheduled
        autoReconnectAttempt = attempt
        autoReconnectInterval = interval
        autoReconnectNextAttemptAt = nextAttemptAt
    }

    func resetAutoReconnectState() {
        isAutoReconnectScheduled = false
        autoReconnectAttempt = 0
        autoReconnectInterval = 0
        autoReconnectNextAttemptAt = nil
    }

    // MARK: - Typing Indicator

    private func startTypingCleanupTimer() {
        stopTypingCleanupTimer()

        typingCleanupTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self.pruneExpiredTypingIndicators()
            }
        }
    }

    private func stopTypingCleanupTimer() {
        typingCleanupTask?.cancel()
        typingCleanupTask = nil
    }

    private func pruneExpiredTypingIndicators(referenceDate: Date = .now) {
        for chat in chats + private_chats {
            chat.removeExpiredTypingUsers(referenceDate: referenceDate)
        }
    }

    private func clearAllTypingState() {
        activeOutgoingTypingChatIDs.removeAll()

        for chat in chats + private_chats {
            chat.clearAllTyping()
        }
    }

    private func sendOutgoingTypingStopSignals() {
        guard !activeOutgoingTypingChatIDs.isEmpty else { return }

        let chatIDs = activeOutgoingTypingChatIDs
        activeOutgoingTypingChatIDs.removeAll()

        guard connection != nil else { return }

        for chatID in chatIDs {
            let message = P7Message(withName: "wired.chat.send_typing", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            message.addParameter(field: "wired.chat.typing", value: false)

            Task {
                _ = try? await connectionController.socketClient.send(message, on: id)
            }
        }
    }

    func setChatTyping(chatID: UInt32, isTyping: Bool) async {
        guard let chat = chat(withID: chatID), chat.canWrite || !isTyping else {
            activeOutgoingTypingChatIDs.remove(chatID)
            return
        }

        if !isTyping && !activeOutgoingTypingChatIDs.contains(chatID) {
            return
        }

        if isTyping {
            activeOutgoingTypingChatIDs.insert(chatID)
        } else {
            activeOutgoingTypingChatIDs.remove(chatID)
        }

        guard connection != nil else { return }

        let message = P7Message(withName: "wired.chat.send_typing", spec: spec)
        message.addParameter(field: "wired.chat.id", value: chatID)
        message.addParameter(field: "wired.chat.typing", value: isTyping)

        _ = try? await send(message)
    }

    func applyIncomingChatTyping(chatID: UInt32, userID: UInt32, isTyping: Bool) {
        guard let chat = chat(withID: chatID), userID != self.userID else { return }
        if hidesSomebody, let user = chat.users.first(where: { $0.id == userID }), isHidden(user) { return }

        if isTyping {
            chat.setTyping(userID: userID, expiresAt: Date().addingTimeInterval(incomingTypingTimeout))
        } else {
            chat.clearTyping(userID: userID)
        }
    }

    func clearIncomingChatTyping(chatID: UInt32, userID: UInt32) {
        guard let chat = chat(withID: chatID) else { return }
        chat.clearTyping(userID: userID)
    }

    // MARK: - Chat Models

    func resetChats() {
        clearAllTypingState()
        chats = []
        private_chats = []
    }

    func resetMessages() {
        selectedMessageConversationID = nil
        messageConversations = []
        offlineUsers = []
        persistMessages()
    }

    // MARK: - Board Models

    func resetBoards() {
        boards = []
        boardsByPath = [:]
        allBoardThreadsLoaded = false
        boardsLoaded = false
        selectedBoardPath = nil
        selectedThreadUUID = nil
        selectedSmartBoardID = nil
        boardSearchResults = []
        isSearchingBoards = false
        pendingBoardPostScrollTarget = nil
        connectionController.updateNotificationsBadge()
    }

    func appendBoard(_ board: Board) {
        board.threadsLoaded = allBoardThreadsLoaded
        let parentPath = board.parentPath
        if parentPath.isEmpty || parentPath == "/" {
            boards.append(board)
        } else if let parent = boardsByPath[parentPath] {
            if parent.children == nil { parent.children = [] }
            parent.children!.append(board)
        }
        boardsByPath[board.path] = board
    }

    /// Pending path remaps from in-place board moves/renames.
    /// The view reads and clears these to update expansion state.
    @ObservationIgnored
    var pendingBoardPathRemaps: [(from: String, to: String)] = []

    /// Move or rename a board in-place without tearing down the tree.
    func moveBoardInTree(from oldPath: String, to newPath: String) {
        guard oldPath != newPath else { return }

        // If the board was already moved (e.g. child notification after parent),
        // check if it's already at the new path — nothing to do.
        guard let board = boardsByPath[oldPath] else {
            if boardsByPath[newPath] != nil { return } // already processed
            // Board not found at old or new path — full re-sync needed
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.reloadBoardsAndThreads()
            }
            return
        }

        let oldParentPath = (oldPath as NSString).deletingLastPathComponent
        let newParentPath = (newPath as NSString).deletingLastPathComponent

        // Collect all boards in the subtree (root + descendants)
        let affectedPaths = boardsByPath.keys
            .filter { $0 == oldPath || $0.hasPrefix(oldPath + "/") }
            .sorted()

        // 1. Remove from old parent
        if oldParentPath.isEmpty || oldParentPath == "/" {
            boards.removeAll { $0.path == oldPath }
        } else {
            boardsByPath[oldParentPath]?.children?.removeAll { $0.path == oldPath }
        }

        // 2. Update paths for the moved board and all its descendants
        for affectedPath in affectedPaths {
            guard let affectedBoard = boardsByPath[affectedPath] else { continue }
            let suffix = String(affectedPath.dropFirst(oldPath.count))
            let updatedPath = newPath + suffix

            boardsByPath.removeValue(forKey: affectedPath)
            affectedBoard.path = updatedPath
            boardsByPath[updatedPath] = affectedBoard

            for thread in affectedBoard.threads {
                thread.boardPath = updatedPath
            }

            pendingBoardPathRemaps.append((from: affectedPath, to: updatedPath))
        }

        // 3. Add to new parent (with fallback to root if parent not found)
        if newParentPath.isEmpty || newParentPath == "/" {
            boards.append(board)
        } else if let newParent = boardsByPath[newParentPath] {
            if newParent.children == nil { newParent.children = [] }
            newParent.children!.append(board)
        } else {
            // New parent not yet in tree (out-of-order notification) — park at root
            // so the board stays visible; a subsequent move will place it correctly.
            boards.append(board)
        }
    }

    func board(path: String) -> Board? {
        boardsByPath[path]
    }

    func thread(uuid: String) -> BoardThread? {
        for board in boardsByPath.values {
            if let t = board.threads.first(where: { $0.uuid == uuid }) { return t }
        }
        return nil
    }

    func thread(boardPath: String, uuid: String) -> BoardThread? {
        board(path: boardPath)?.threads.first(where: { $0.uuid == uuid })
    }

    func reloadBoardsAndThreads() async {
        resetBoards()
        try? await getBoards()
        await bootstrapBoardThreads()
    }

    private func withBoardNetworkActivity<T>(_ operation: () async throws -> T) async rethrows -> T {
        boardNetworkActivityCount += 1
        defer {
            boardNetworkActivityCount = max(0, boardNetworkActivityCount - 1)
        }
        return try await operation()
    }

    func bootstrapBoardThreads() async {
        do {
            try await getAllThreads()
        } catch {
            allBoardThreadsLoaded = false

            let boardsToLoad = boardsByPath.values.sorted { $0.path < $1.path }
            var loadedAllBoards = true

            for board in boardsToLoad {
                do {
                    try await getThreads(forBoard: board)
                } catch {
                    loadedAllBoards = false
                }
            }

            allBoardThreadsLoaded = loadedAllBoards
        }
        await lookUpLastReplies()
    }

    private func persistedBoardReadIDsKey() -> String? {
        guard let key = persistenceKey() else { return nil }
        return "BoardReadIDs|\(key)"
    }

    func markMention(in thread: BoardThread, by nick: String? = nil) {
        // One whose author is not known stays for everybody.
        if let nick, mentionAuthors[thread.uuid] != nil || !mentionedThreads.contains(thread.uuid) {
            mentionAuthors[thread.uuid, default: []].append(nick)
        } else {
            mentionAuthors[thread.uuid] = nil
        }
        mentionedThreads.insert(thread.uuid)
        thread.hasUnreadMention = hasVisibleMention(in: thread)
        persistMentionedThreads()
    }

    private func hasVisibleMention(in thread: BoardThread) -> Bool {
        guard mentionedThreads.contains(thread.uuid) else { return false }
        return !hidesSomebody || mentionAuthors[thread.uuid]?.allSatisfy { isHidden(nick: $0) } != true
    }

    /// The thread is read: what names the user there too, but for what is hidden.
    private func forgetMentions(in thread: BoardThread) {
        guard mentionedThreads.contains(thread.uuid) else { return }
        let hidden = hidesSomebody ? mentionAuthors[thread.uuid]?.filter { isHidden(nick: $0) } ?? [] : []
        if hidden.isEmpty {
            mentionedThreads.remove(thread.uuid)
            mentionAuthors[thread.uuid] = nil
        } else {
            mentionAuthors[thread.uuid] = hidden
        }
        persistMentionedThreads()
    }

    private func persistMentionedThreads() {
        guard let key = persistenceKey() else { return }
        defaults.set(Array(mentionedThreads), forKey: "BoardMentions|\(key)")
        defaults.set(mentionAuthors, forKey: "BoardMentionAuthors|\(key)")
    }

    private func loadPersistedBoardReadIDs() {
        guard let key = persistedBoardReadIDsKey() else { return }
        if let key = persistenceKey() {
            mentionedThreads = Set(defaults.stringArray(forKey: "BoardMentions|\(key)") ?? [])
            let authors = defaults.dictionary(forKey: "BoardMentionAuthors|\(key)") as? [String: [String]] ?? [:]
            mentionAuthors = authors.filter { mentionedThreads.contains($0.key) }
        }
        guard let data = defaults.data(forKey: key) else {
            boardReadIDs = []
            return
        }

        do {
            let decoded = try JSONDecoder().decode([String].self, from: data)
            boardReadIDs = Set(decoded)
        } catch {
            boardReadIDs = Set(defaults.stringArray(forKey: key) ?? [])
        }

        refreshAllBoardUnreadStates()
    }

    private func persistBoardReadIDs() {
        guard let key = persistedBoardReadIDsKey() else { return }
        let encoded = Array(boardReadIDs).sorted()

        do {
            defaults.set(try JSONEncoder().encode(encoded), forKey: key)
        } catch {
            defaults.set(encoded, forKey: key)
        }
    }

    private func unreadMarker(for thread: BoardThread) -> String {
        thread.lastReplyUUID ?? thread.uuid
    }

    private func isThreadUnread(_ thread: BoardThread) -> Bool {
        guard !boardReadIDs.contains(unreadMarker(for: thread)) else { return false }
        guard hidesSomebody else { return true }
        return !boardReadIDs.contains(lastVisibleReply(of: thread) ?? thread.uuid)
    }

    private func isPostUnread(_ post: BoardPost, in thread: BoardThread) -> Bool {
        if post.isThreadBody {
            guard lastVisibleReply(of: thread) == nil else { return false }
            return !boardReadIDs.contains(thread.uuid)
        }

        return !boardReadIDs.contains(post.uuid)
    }

    func refreshThreadUnreadState(for thread: BoardThread, updateBadge: Bool = true) {
        markIfHidden(thread)
        thread.isUnreadThread = isThreadUnread(thread)
        if !thread.isUnreadThread { forgetMentions(in: thread) }
        // The threads are made anew each time the boards are fetched, after a reconnection for example.
        thread.hasUnreadMention = hasVisibleMention(in: thread)

        var unreadCount = 0
        for post in thread.posts {
            let unread = !post.isHidden && isPostUnread(post, in: thread)
            post.isUnread = unread
            if unread {
                unreadCount += 1
            }
        }

        thread.unreadPostsCount = max(unreadCount, thread.isUnreadThread ? 1 : 0)

        if updateBadge {
            connectionController.updateNotificationsBadge()
        }
    }

    func refreshAllBoardUnreadStates() {
        for board in boardsByPath.values {
            for thread in board.threads {
                refreshThreadUnreadState(for: thread, updateBadge: false)
            }
        }
        connectionController.updateNotificationsBadge()
    }

    private func markThreadAsRead(_ thread: BoardThread, persist: Bool, updateBadge: Bool) {
        // What is hidden was not read: it is still to be when it is shown again.
        guard !thread.isHidden else { return }
        boardReadIDs.insert(thread.uuid)
        if let latestReplyUUID = lastVisibleReply(of: thread) {
            boardReadIDs.insert(latestReplyUUID)
        }
        for post in thread.posts where !post.isThreadBody && !post.isHidden {
            boardReadIDs.insert(post.uuid)
        }
        thread.markReactionsRead { isHidden(nick: $0) }
        if persist {
            persistBoardReadIDs()
        }
        refreshThreadUnreadState(for: thread, updateBadge: updateBadge)
    }

    func markThreadAsRead(_ thread: BoardThread) {
        markThreadAsRead(thread, persist: true, updateBadge: true)
    }

    func markThreadAsRead(boardPath: String, threadUUID: String) {
        guard let thread = thread(boardPath: boardPath, uuid: threadUUID) else { return }
        markThreadAsRead(thread)
    }

    private func markThreadAsUnread(_ thread: BoardThread, persist: Bool, updateBadge: Bool) {
        if let latestReplyUUID = thread.lastReplyUUID { boardReadIDs.remove(latestReplyUUID) }
        boardReadIDs.remove(lastVisibleReply(of: thread) ?? thread.uuid)
        if persist {
            persistBoardReadIDs()
        }
        refreshThreadUnreadState(for: thread, updateBadge: updateBadge)
    }

    func markThreadAsUnread(_ thread: BoardThread) {
        markThreadAsUnread(thread, persist: true, updateBadge: true)
    }

    func markThreadsAsRead(_ threads: [BoardThread]) {
        let uniqueThreads = Array(Dictionary(grouping: threads, by: \.uuid).values.compactMap(\.first))
        guard !uniqueThreads.isEmpty else { return }

        for thread in uniqueThreads {
            markThreadAsRead(thread, persist: false, updateBadge: false)
        }

        persistBoardReadIDs()
        connectionController.updateNotificationsBadge()
    }

    func markThreadsAsUnread(_ threads: [BoardThread]) {
        let uniqueThreads = Array(Dictionary(grouping: threads, by: \.uuid).values.compactMap(\.first))
        guard !uniqueThreads.isEmpty else { return }

        for thread in uniqueThreads {
            markThreadAsUnread(thread, persist: false, updateBadge: false)
        }

        persistBoardReadIDs()
        connectionController.updateNotificationsBadge()
    }

    func markAllBoardThreadsAsRead() {
        markThreadsAsRead(boardsByPath.values.flatMap(\.threads))
    }

    func applyBoardThreadListState(to thread: BoardThread) {
        refreshThreadUnreadState(for: thread)
    }

    func markOwnThreadAsRead(_ thread: BoardThread, postUUID: String? = nil) {
        boardReadIDs.insert(thread.uuid)
        if let latestReplyUUID = thread.lastReplyUUID {
            boardReadIDs.insert(latestReplyUUID)
        }
        if let postUUID {
            boardReadIDs.insert(postUUID)
        }
        persistBoardReadIDs()
        refreshThreadUnreadState(for: thread)
    }

    func markSelectedThreadAsReadIfVisible() {
        guard
            let boardPath = selectedBoardPath,
            let threadUUID = selectedThreadUUID,
            let thread = thread(boardPath: boardPath, uuid: threadUUID),
            connectionController.shouldAutoMarkBoardThreadAsRead(in: self, thread: thread)
        else {
            return
        }

        markThreadAsRead(thread)
    }

    func appendChat(_ chat: Chat) {
        guard !chats.contains(where: { $0.id == chat.id }) else {
            return
        }
        chats.append(chat)
    }

    func appendPrivateChat(_ chat: Chat) {
        guard private_chats.contains(where: { $0.id == chat.id }) == false else {
            return
        }
        private_chats.append(chat)
    }

    func removePrivateChat(_ chatID: UInt32) {
        chat(withID: chatID)?.clearAllTyping()
        private_chats.removeAll { $0.id == chatID }

        if selectedChatID == chatID {
            selectedChatID = 1
        }
    }

    func removePublicChat(_ chatID: UInt32) {
        chats.first(where: { $0.id == chatID })?.clearAllTyping()
        chats.removeAll { $0.id == chatID }
        _ = removeAutoJoinPublicChat(chatID)
        forgetReturn(to: chatID)

        if selectedChatID == chatID {
            selectedChatID = 1
        }
    }

    func chat(withID chatID: UInt32) -> Chat? {
        let publicChat = chats.first(where: { $0.id == chatID })
        let privateChat = private_chats.first(where: { $0.id == chatID })

        if let publicChat {
            return publicChat
        }

        if let privateChat {
            return privateChat
        }

        return nil
    }

    // MARK: - Messages

    func messageConversation(withID conversationID: UUID?) -> MessageConversation? {
        guard let conversationID else { return nil }
        return messageConversations.first(where: { $0.id == conversationID })
    }

    func ensureBroadcastConversation() -> MessageConversation {
        if let conversation = messageConversations.first(where: { $0.kind == .broadcast }) {
            return conversation
        }

        let conversation = MessageConversation(
            kind: .broadcast,
            title: "Broadcasts"
        )
        messageConversations.append(conversation)
        sortMessageConversations()
        persistMessages()
        return conversation
    }

    func openPrivateMessageConversation(with user: User) -> MessageConversation {
        let conversation = ensureDirectConversation(
            nick: user.nick,
            userID: user.id,
            login: user.login.isEmpty ? nil : user.login
        )
        selectedMessageConversationID = conversation.id
        selectedTab = .messages
        resetUnreads(conversation)
        persistMessages()
        return conversation
    }

    func ensureDirectConversation(
        nick: String,
        userID: UInt32?,
        login: String? = nil
    ) -> MessageConversation {
        let login = MessageConversation.identifyingLogin(login)

        // 1. Match by login (most stable — survives session reconnects)
        if let login, !login.isEmpty,
           let conversation = messageConversations.first(where: {
               $0.kind == .direct && $0.participantLogin == login
           }) {
            if let userID { conversation.participantUserID = userID }
            rename(conversation, to: nick)
            return conversation
        }

        // 2. Match by userID (survives nick changes within a session)
        if let userID, let conversation = messageConversations.first(where: {
            $0.kind == .direct && $0.participantUserID == userID
        }) {
            if let login, !login.isEmpty { conversation.participantLogin = login }
            rename(conversation, to: nick)
            return conversation
        }

        // 3. Fallback: match by nick. Anyone can take the nick of someone else, so this never
        //    links an account to a conversation, nor joins a conversation linked to an account.
        if login?.isEmpty ?? true, let conversation = messageConversations.first(where: {
            $0.kind == .direct && $0.participantNick == nick && $0.participantLogin == nil
                && $0.participantUserID.flatMap { onlineUser(withID: $0) } == nil
        }) {
            if let userID { conversation.participantUserID = userID }
            return conversation
        }

        // 4. Create new
        let conversation = MessageConversation(
            kind: .direct,
            title: nick,
            participantNick: nick,
            participantUserID: userID,
            participantLogin: login
        )
        markIfHidden(conversation)
        messageConversations.append(conversation)
        sortMessageConversations()
        persistMessages()
        return conversation
    }

    private func rename(_ conversation: MessageConversation, to nick: String) {
        guard !nick.hasPrefix("User #"), conversation.participantNick != nick else { return }
        conversation.participantNick = nick
        conversation.title = nick
    }

    var currentLogin: String? {
        if let config = connectionController.configuration(for: id) {
            return config.login.isEmpty ? nil : config.login
        }
        let urlLogin = connection?.url.login ?? ""
        return urlLogin.isEmpty ? nil : urlLogin
    }

    /// Stable per-server account identifier ("<host>|<login>") used to scope
    /// the offline-messaging Keychain entry. Returning a host-qualified value
    /// avoids collisions when the same login exists on multiple Wired servers.
    private var keypairAccountID: String? {
        if let configuration = connectionController.configuration(for: id) {
            let host = configuration.hostname.lowercased()
            let login = configuration.login.lowercased()
            guard !host.isEmpty, !login.isEmpty else { return nil }
            return "\(host)|\(login)"
        }
        if let url = connection?.url {
            let host = url.hostname.lowercased()
            let login = url.login.lowercased()
            guard !host.isEmpty, !login.isEmpty else { return nil }
            return "\(host)|\(login)"
        }
        return nil
    }

    func receiveOfflineUserList(login: String, nick: String?) {
        guard MessageConversation.identifyingLogin(login) != nil else { return }
        guard !offlineUsers.contains(where: { $0.login == login }) else { return }
        offlineUsers.append(OfflineUser(login: login, nick: nick))
        offlineUsers.sort { $0.nick.localizedCaseInsensitiveCompare($1.nick) == .orderedAscending }
    }

    func sendPrivateMessage(_ text: String, in conversation: MessageConversation, attachments: [ChatDraftAttachment] = []) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard conversation.kind == .direct else { return }

        // Someone who seems to be here is looked for before the message is left for later.
        await findCorrespondent(of: conversation)

        if let onlineID = resolvedRecipientUserID(for: conversation) {
            learnAccount(of: onlineID, for: conversation)
        }

        // Without a user ID from this session, only the login reliably identifies the recipient.
        if resolvedRecipientUserID(for: conversation) == nil,
           let login = conversation.participantLogin,
           hasPrivilege("wired.account.message.send_offline_messages") {
            guard attachments.isEmpty else {
                throw WiredError(
                    withTitle: NSLocalizedString("Offline Message", comment: ""),
                    message: NSLocalizedString("Attachments can't be sent in an offline message. To send them, open a private message from the user list when this person is connected.", comment: "")
                )
            }
            try await sendOfflineMessage(trimmed, toLogin: login, nick: conversation.participantNick)
            appendOwnPrivateMessage(trimmed, to: conversation)
            return
        }

        guard let recipientUserID = resolvedRecipientUserID(for: conversation) else {
            throw WiredError(
                withTitle: NSLocalizedString("Private Message", comment: ""),
                message: NSLocalizedString("This person has left: no message can be left for them.", comment: "")
            )
        }

        try ChatDraftAttachment.validateDraftCollection(attachments)

        var attachmentIDs: [String] = []
        attachmentIDs.reserveCapacity(attachments.count)

        for attachment in attachments {
            attachmentIDs.append(try await uploadPrivateMessageAttachment(attachment, toUserID: recipientUserID))
        }

        let message = P7Message(withName: "wired.message.send_message", spec: spec)
        message.addParameter(field: "wired.user.id", value: recipientUserID)
        message.addParameter(field: "wired.message.message", value: trimmed)
        if !attachmentIDs.isEmpty {
            message.addParameter(field: "wired.attachment.ids", value: attachmentIDs)
        }

        if let response = try await send(message), response.name == "wired.error" {
            throw WiredError(message: response)
        }

        let descriptors = zip(attachments, attachmentIDs).map { attachment, id in
            ChatAttachmentDescriptor(
                id: id,
                name: attachment.fileName,
                mediaType: attachment.mediaType,
                size: attachment.size,
                sha256: sentDigests[id.lowercased()] ?? "",
                inlinePreview: attachment.isImage,
                width: nil,
                height: nil
            )
        }

        appendOwnPrivateMessage(trimmed, attachments: descriptors, to: conversation)
    }

    func sendBroadcastMessage(_ text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let message = P7Message(withName: "wired.message.send_broadcast", spec: spec)
        message.addParameter(field: "wired.message.broadcast", value: trimmed)

        if let response = try await send(message), response.name == "wired.error" {
            throw WiredError(message: response)
        }

        let conversation = ensureBroadcastConversation()
        appendOwnMessage(trimmed, to: conversation, isBroadcast: true)
    }

    /// Finds out, while the person is connected, which account a conversation is with, so
    /// that it can go on as offline messages once they leave. A nick alone proves nothing,
    /// so the account is asked from the server for this very session.
    func learnAccount(of userID: UInt32, for conversation: MessageConversation) {
        guard conversation.kind == .direct, conversation.participantLogin == nil else { return }
        guard hasPrivilege("wired.account.user.get_info"),
              hasPrivilege("wired.account.message.send_offline_messages") else { return }

        Task { @MainActor in
            await refreshUserInfo(userID, silent: true)
            guard conversation.participantLogin == nil,
                  conversation.participantUserID == userID,
                  let login = onlineUser(withID: userID)?.login, !login.isEmpty else { return }
            guard MessageConversation.identifyingLogin(login) != nil else { return }
            // Another conversation is already linked to that account (opened from the list of
            // absent users, for example): it is the same person, so the two become one.
            if let other = messageConversations.first(where: {
                $0.id != conversation.id && $0.kind == .direct && $0.participantLogin == login
            }) {
                conversation.messages = (other.messages + conversation.messages).sorted { $0.date < $1.date }
                conversation.unreadMessagesCount += other.unreadMessagesCount
                let wasSelected = selectedMessageConversationID == other.id
                messageConversations.removeAll { $0.id == other.id }
                // What was being written to them goes on in the conversation that stays.
                giveBackDraft(messageDrafts.removeValue(forKey: other.id) ?? "", files: messageDraftAttachments.removeValue(forKey: other.id) ?? [], to: conversation.id)
                if wasSelected { selectedMessageConversationID = conversation.id }
            }
            conversation.participantLogin = login
            markIfHidden(conversation)
            sortMessageConversations()
            connectionController.updateNotificationsBadge()
            persistMessages()
        }
    }

    func receivePrivateMessage(from userID: UInt32, text: String, attachments: [ChatAttachmentDescriptor] = []) {
        let sender = onlineUser(withID: userID)
        let nick = sender?.nick ?? "User #\(userID)"
        let icon = sender?.icon
        let conversation = ensureDirectConversation(
            nick: sender.map { conversationNick(of: $0) } ?? nick,
            userID: userID
        )
        markIfHidden(conversation)
        learnAccount(of: userID, for: conversation)
        appendIncomingMessage(
            text,
            fromNick: nick,
            userID: userID,
            icon: icon,
            attachments: attachments,
            to: conversation
        )
    }

    func receiveBroadcastMessage(from userID: UInt32, text: String) {
        let sender = onlineUser(withID: userID)
        let nick = sender?.nick ?? "User #\(userID)"
        let icon = sender?.icon
        let conversation = ensureBroadcastConversation()
        appendIncomingMessage(
            text,
            fromNick: nick,
            userID: userID,
            icon: icon,
            to: conversation
        )
    }

    func resetUnreads(_ conversation: MessageConversation) {
        conversation.unreadMessagesCount = 0
        connectionController.updateNotificationsBadge()
        persistMessages()
    }

    func deleteMessageConversation(withID conversationID: UUID) {
        guard let index = messageConversations.firstIndex(where: { $0.id == conversationID }) else { return }

        messageConversations.remove(at: index)

        if selectedMessageConversationID == conversationID {
            selectedMessageConversationID = messageConversations.first { !$0.isHidden }?.id
        }

        connectionController.updateNotificationsBadge()
        persistMessages()
    }

    func canSendMessage(to conversation: MessageConversation) -> Bool {
        switch conversation.kind {
        case .broadcast:
            return hasPrivilege("wired.account.message.broadcast")
        case .direct:
            guard hasPrivilege("wired.account.message.send_messages") else { return false }
            if resolvedRecipientUserID(for: conversation) != nil { return true }
            // Allow sending as offline message if recipient has a known login and privilege is granted
            return conversation.participantLogin != nil
                && hasPrivilege("wired.account.message.send_offline_messages")
        }
    }

    /// The person a conversation is with, if they are known to be connected: the same answer as
    /// for sending them a message.
    func onlineUser(for conversation: MessageConversation) -> User? {
        connectedUserID(of: conversation).flatMap(onlineUser(withID:))
    }

    /// Where the person is, as far as this session knows.
    func presence(of conversation: MessageConversation) -> CorrespondentPresence {
        if let userID = connectedUserID(of: conversation) { return .connected(userID: userID) }
        // The list of users is not there yet: nobody is absent.
        guard status == .connected, joined else { return .unknown }
        // Someone has that nick, and it is not known who: too many, or their account still to be asked.
        return candidates(for: conversation).isEmpty ? .absent : .unknown
    }

    /// The people connected who could be the one the conversation is with. The nick proves
    /// nothing: those known to have another account are left out.
    func candidates(for conversation: MessageConversation) -> [User] {
        guard conversation.kind == .direct, let nick = conversation.participantNick else { return [] }
        var seen: Set<UInt32> = [userID]
        let namesakes = peopleHere.filter { $0.nick == nick && seen.insert($0.id).inserted }
        guard let login = conversation.participantLogin else { return namesakes }
        return namesakes.filter { $0.login.isEmpty || $0.login.caseInsensitiveCompare(login) == .orderedSame }
    }

    /// Finds again, in this session, the person a conversation linked to an account is with. The
    /// server gives everyone another number at each session, so it is asked for the account of
    /// those who have the nick: once each, and only for a conversation on screen or written to.
    func findCorrespondent(of conversation: MessageConversation) async {
        guard status == .connected, joined, let login = conversation.participantLogin,
              connectedUserID(of: conversation) == nil,
              hasPrivilege("wired.account.user.get_info") else { return }

        for user in candidates(for: conversation).prefix(5) where user.login.isEmpty {
            let question = accountQuestions[user.id] ?? Task { await refreshUserInfo(user.id, silent: true) }
            accountQuestions[user.id] = question
            await question.value
            if user.login.caseInsensitiveCompare(login) == .orderedSame { break }
        }
        _ = resolvedRecipientUserID(for: conversation)
    }

    /// Changes when someone who could be the correspondent comes or goes.
    func correspondentKey(for conversation: MessageConversation) -> [UInt32] {
        guard status == .connected, joined else { return [] }
        return [0] + candidates(for: conversation).map(\.id).sorted()
    }

    func messageConversationIcon(for conversation: MessageConversation) -> Data? {
        onlineUser(for: conversation)?.icon
    }

    private func appendOwnPrivateMessage(_ text: String, attachments: [ChatAttachmentDescriptor] = [], to conversation: MessageConversation) {
        appendOwnMessage(text, attachments: attachments, to: conversation, isBroadcast: false)
    }

    private func appendOwnMessage(_ text: String, attachments: [ChatAttachmentDescriptor] = [], to conversation: MessageConversation, isBroadcast: Bool) {
        let me = onlineUser(withID: userID)
        let nick = me?.nick ?? "You"
        let icon = me?.icon
        conversation.messages.append(
            MessageEvent(
                senderNick: nick,
                senderUserID: userID,
                senderIcon: icon,
                text: text,
                isFromCurrentUser: true,
                attachments: attachments
            )
        )
        if selectedMessageConversationID == nil || selectedMessageConversationID == conversation.id {
            selectedMessageConversationID = conversation.id
        }
        resetUnreads(conversation)
        sortMessageConversations()
        if selectedTab != .messages && !isBroadcast {
            connectionController.updateNotificationsBadge()
        }
        persistMessages()
    }

    private func appendIncomingMessage(
        _ text: String,
        fromNick nick: String,
        userID: UInt32,
        icon: Data?,
        attachments: [ChatAttachmentDescriptor] = [],
        to conversation: MessageConversation
    ) {
        conversation.messages.append(
            MessageEvent(
                senderNick: nick,
                senderUserID: userID,
                senderIcon: icon,
                text: text,
                isFromCurrentUser: false,
                attachments: attachments
            )
        )

        if !isBeingRead(conversation) {
            conversation.unreadMessagesCount += 1
        }

        sortMessageConversations()
        connectionController.updateNotificationsBadge()
        persistMessages()
    }

    /// Read at once only if the conversation is open in a window the user is looking at: the server
    /// may not be the one on screen.
    private func isBeingRead(_ conversation: MessageConversation) -> Bool {
        !conversation.isHidden && selectedTab == .messages && selectedMessageConversationID == conversation.id
            && connectionController.isBeingLookedAt(id)
    }

    private func sortMessageConversations() {
        messageConversations.sort {
            let leftDate = $0.lastMessageDate ?? .distantPast
            let rightDate = $1.lastMessageDate ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    // MARK: - Message Persistence

    private func loadPersistedMessagesIfNeeded() {
        guard !didLoadPersistedMessages else { return }
        guard modelContext != nil else { return }
        didLoadPersistedMessages = true
        loadPersistedMessages()
    }

    private func loadPersistedMessages() {
        guard let modelContext else { return }
        guard let key = persistenceKey() else { return }

        do {
            let privateDescriptor = FetchDescriptor<StoredPrivateConversation>(
                predicate: #Predicate<StoredPrivateConversation> { $0.connectionKey == key }
            )
            let storedPrivateConversations = try modelContext.fetch(privateDescriptor)
            let restoredPrivateConversations = storedPrivateConversations.map { storedConversation in
                let conversation = MessageConversation(
                    id: storedConversation.conversationID,
                    kind: .direct,
                    title: storedConversation.title,
                    participantNick: storedConversation.participantNick,
                    participantLogin: storedConversation.participantLogin
                )
                conversation.unreadMessagesCount = storedConversation.unreadMessagesCount
                conversation.messages = storedConversation.messages
                    .sorted(by: { $0.date < $1.date })
                    .map { storedMessage in
                        MessageEvent(
                            id: storedMessage.eventID,
                            senderNick: storedMessage.senderNick,
                            senderUserID: storedMessage.senderUserID,
                            senderIcon: storedMessage.senderIcon,
                            text: storedMessage.text,
                            date: storedMessage.date,
                            isFromCurrentUser: storedMessage.isFromCurrentUser,
                            attachments: decodeStoredAttachmentDescriptors(from: storedMessage.attachmentDescriptorsData)
                        )
                    }
                return conversation
            }

            let broadcastDescriptor = FetchDescriptor<StoredBroadcastConversation>(
                predicate: #Predicate<StoredBroadcastConversation> { $0.connectionKey == key }
            )
            let storedBroadcastConversations = try modelContext.fetch(broadcastDescriptor)
            let restoredBroadcastConversations = storedBroadcastConversations.map { storedConversation in
                let conversation = MessageConversation(
                    id: storedConversation.conversationID,
                    kind: .broadcast,
                    title: storedConversation.title
                )
                conversation.unreadMessagesCount = storedConversation.unreadMessagesCount
                conversation.messages = storedConversation.messages
                    .sorted(by: { $0.date < $1.date })
                    .map { storedMessage in
                        MessageEvent(
                            id: storedMessage.eventID,
                            senderNick: storedMessage.senderNick,
                            senderUserID: storedMessage.senderUserID,
                            senderIcon: storedMessage.senderIcon,
                            text: storedMessage.text,
                            date: storedMessage.date,
                            isFromCurrentUser: storedMessage.isFromCurrentUser
                        )
                    }
                return conversation
            }

            messageConversations = restoredPrivateConversations + restoredBroadcastConversations
            for conversation in messageConversations { markIfHidden(conversation) }
            sortMessageConversations()

            let selectionDescriptor = FetchDescriptor<StoredMessageSelection>(
                predicate: #Predicate<StoredMessageSelection> { $0.connectionKey == key }
            )
            let selection = try modelContext.fetch(selectionDescriptor).first
            selectedMessageConversationID = selection?.selectedConversationID

            if selectedMessageConversationID == nil || messageConversation(withID: selectedMessageConversationID)?.isHidden == true {
                selectedMessageConversationID = messageConversations.first { !$0.isHidden }?.id
            }
        } catch {
            print("[Messages] load failed:", error)
        }
    }

    @discardableResult
    private func persistMessages() -> Bool {
        guard let modelContext else { return false }
        guard let key = persistenceKey() else { return false }

        do {
            // --- Private conversations (upsert) ---
            let privateDescriptor = FetchDescriptor<StoredPrivateConversation>(
                predicate: #Predicate<StoredPrivateConversation> { $0.connectionKey == key }
            )
            let existingPrivateConversations = try modelContext.fetch(privateDescriptor)
            let inMemoryPrivateIDs = Set(messageConversations.filter { $0.kind == .direct }.map { $0.id })

            for stored in existingPrivateConversations where !inMemoryPrivateIDs.contains(stored.conversationID) {
                modelContext.delete(stored)
            }

            for conversation in messageConversations where conversation.kind == .direct {
                let storedConversation: StoredPrivateConversation
                if let existing = existingPrivateConversations.first(where: { $0.conversationID == conversation.id }) {
                    existing.title = conversation.title
                    existing.participantNick = conversation.participantNick
                    existing.participantUserID = conversation.participantUserID
                    existing.participantLogin = conversation.participantLogin
                    existing.unreadMessagesCount = conversation.unreadMessagesCount
                    existing.lastUpdatedAt = conversation.lastMessageDate ?? .distantPast
                    storedConversation = existing
                } else {
                    let new = StoredPrivateConversation(
                        conversationID: conversation.id,
                        connectionKey: key,
                        title: conversation.title,
                        participantNick: conversation.participantNick,
                        participantUserID: conversation.participantUserID,
                        participantLogin: conversation.participantLogin,
                        unreadMessagesCount: conversation.unreadMessagesCount,
                        lastUpdatedAt: conversation.lastMessageDate ?? .distantPast
                    )
                    modelContext.insert(new)
                    storedConversation = new
                }

                let existingMessageIDs = Set(storedConversation.messages.map { $0.eventID })
                for message in conversation.messages where !existingMessageIDs.contains(message.id) {
                    let storedMessage = StoredPrivateMessage(
                        eventID: message.id,
                        senderNick: message.senderNick,
                        senderUserID: message.senderUserID,
                        senderIcon: message.senderIcon,
                        text: message.text,
                        date: message.date,
                        isFromCurrentUser: message.isFromCurrentUser,
                        attachmentDescriptorsData: encodeStoredAttachmentDescriptors(message.attachments),
                        conversation: storedConversation
                    )
                    modelContext.insert(storedMessage)
                }
            }

            // --- Broadcast conversations (upsert) ---
            let broadcastDescriptor = FetchDescriptor<StoredBroadcastConversation>(
                predicate: #Predicate<StoredBroadcastConversation> { $0.connectionKey == key }
            )
            let existingBroadcastConversations = try modelContext.fetch(broadcastDescriptor)
            let inMemoryBroadcastIDs = Set(messageConversations.filter { $0.kind == .broadcast }.map { $0.id })

            for stored in existingBroadcastConversations where !inMemoryBroadcastIDs.contains(stored.conversationID) {
                modelContext.delete(stored)
            }

            for conversation in messageConversations where conversation.kind == .broadcast {
                let storedConversation: StoredBroadcastConversation
                if let existing = existingBroadcastConversations.first(where: { $0.conversationID == conversation.id }) {
                    existing.title = conversation.title
                    existing.unreadMessagesCount = conversation.unreadMessagesCount
                    existing.lastUpdatedAt = conversation.lastMessageDate ?? .distantPast
                    storedConversation = existing
                } else {
                    let new = StoredBroadcastConversation(
                        conversationID: conversation.id,
                        connectionKey: key,
                        title: conversation.title,
                        unreadMessagesCount: conversation.unreadMessagesCount,
                        lastUpdatedAt: conversation.lastMessageDate ?? .distantPast
                    )
                    modelContext.insert(new)
                    storedConversation = new
                }

                let existingMessageIDs = Set(storedConversation.messages.map { $0.eventID })
                for message in conversation.messages where !existingMessageIDs.contains(message.id) {
                    let storedMessage = StoredBroadcastMessage(
                        eventID: message.id,
                        senderNick: message.senderNick,
                        senderUserID: message.senderUserID,
                        senderIcon: message.senderIcon,
                        text: message.text,
                        date: message.date,
                        isFromCurrentUser: message.isFromCurrentUser,
                        conversation: storedConversation
                    )
                    modelContext.insert(storedMessage)
                }
            }

            // --- Selection ---
            let selectionDescriptor = FetchDescriptor<StoredMessageSelection>(
                predicate: #Predicate<StoredMessageSelection> { $0.connectionKey == key }
            )
            if let storedSelection = try modelContext.fetch(selectionDescriptor).first {
                storedSelection.selectedConversationID = selectedMessageConversationID
            } else {
                let newSelection = StoredMessageSelection(
                    connectionKey: key,
                    selectedConversationID: selectedMessageConversationID
                )
                modelContext.insert(newSelection)
            }

            try modelContext.save()
            return true
        } catch {
            print("[Messages] save failed:", error)
            return false
        }
    }

    private func encodeStoredAttachmentDescriptors(_ descriptors: [ChatAttachmentDescriptor]) -> Data? {
        guard !descriptors.isEmpty else { return nil }
        return try? JSONEncoder().encode(descriptors)
    }

    private func decodeStoredAttachmentDescriptors(from data: Data?) -> [ChatAttachmentDescriptor] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([ChatAttachmentDescriptor].self, from: data)) ?? []
    }

    /// "host|login": where this Mac keeps the history of this server's chats.
    var historyKey: String? { persistenceKey() }

    private func persistenceKey() -> String? {
        if let configuration = connectionController.configuration(for: id) {
            return "\(configuration.hostname.lowercased())|\(configuration.login.lowercased())"
        }

        if let url = connection?.url {
            return "\(url.hostname.lowercased())|\(url.login.lowercased())"
        }

        return nil
    }

    private func autoJoinPublicChatsStorageKey() -> String? {
        guard let key = persistenceKey() else { return nil }
        return "\(Self.autoJoinPublicChatsStoragePrefix).\(key)"
    }

    private func loadAutoJoinPublicChatIDs() -> Set<UInt32> {
        guard let storageKey = autoJoinPublicChatsStorageKey() else { return [] }
        let storedValues = defaults.array(forKey: storageKey) ?? []

        return Set(
            storedValues.compactMap { value in
                if let number = value as? NSNumber {
                    return number.uint32Value
                }

                if let intValue = value as? Int,
                   intValue > 0,
                   intValue <= Int(UInt32.max) {
                    return UInt32(intValue)
                }

                if let stringValue = value as? String {
                    return UInt32(stringValue)
                }

                return nil
            }
            .filter { $0 > 1 }
        )
    }

    private func saveAutoJoinPublicChatIDs(_ chatIDs: Set<UInt32>) {
        guard let storageKey = autoJoinPublicChatsStorageKey() else { return }
        let normalizedIDs = chatIDs.filter { $0 > 1 }

        if normalizedIDs.isEmpty {
            defaults.removeObject(forKey: storageKey)
            return
        }

        defaults.set(normalizedIDs.map(Int.init).sorted(), forKey: storageKey)
    }

    func shouldJoinPublicChatAtLogin(_ chatID: UInt32) -> Bool {
        if chatID == 1 {
            return true
        }

        return chatsToJoinAgain.contains(chatID) || loadAutoJoinPublicChatIDs().contains(chatID)
    }

    /// Back in a chat, or out of it by choice: it is not to be joined again.
    func forgetReturn(to chatID: UInt32) { chatsToJoinAgain.remove(chatID) }

    /// The user disconnected: the next session starts from the preferences alone.
    func forgetReturns() { chatsToJoinAgain = [] }

    func isAutoJoinEnabled(forPublicChatID chatID: UInt32) -> Bool {
        guard chatID > 1 else { return false }
        return loadAutoJoinPublicChatIDs().contains(chatID)
    }

    func setAutoJoinEnabled(_ isEnabled: Bool, forPublicChatID chatID: UInt32) {
        guard chatID > 1 else { return }

        var chatIDs = loadAutoJoinPublicChatIDs()
        if isEnabled {
            chatIDs.insert(chatID)
        } else {
            chatIDs.remove(chatID)
        }
        saveAutoJoinPublicChatIDs(chatIDs)
    }

    @discardableResult
    func removeAutoJoinPublicChat(_ chatID: UInt32) -> Bool {
        guard chatID > 1 else { return false }

        var chatIDs = loadAutoJoinPublicChatIDs()
        let didRemove = chatIDs.remove(chatID) != nil
        if didRemove {
            saveAutoJoinPublicChatIDs(chatIDs)
        }
        return didRemove
    }

    // MARK: - Chat History Archiving

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    func archiveChatMessage(_ event: ChatEvent, chatID: UInt32, chatName: String) {
        guard let modelContext, let key = persistenceKey() else { return }
        let stored = StoredChatMessage(
            eventID: event.id,
            connectionKey: key,
            chatID: chatID,
            chatName: chatName,
            senderNick: event.user.nick,
            senderUserID: event.user.id,
            senderIcon: event.user.icon,
            senderColor: event.user.color,
            text: event.text,
            type: event.type.rawStorageValue,
            date: event.date,
            dayKey: Self.dayKeyFormatter.string(from: event.date),
            isFromCurrentUser: event.user.id == userID
        )
        stored.senderOrigin = event.user.origin
        modelContext.insert(stored)
        do {
            try modelContext.save()
        } catch {
            print("[ChatHistory] archive failed:", error)
        }
    }

    func checkArchiveAvailability(for chat: Chat) {
        guard let modelContext, let key = persistenceKey() else { return }
        guard UserDefaults.standard.bool(forKey: "ArchiveChatHistory") else { return }
        let chatID = chat.id
        do {
            var descriptor = FetchDescriptor<StoredChatMessage>(
                predicate: #Predicate<StoredChatMessage> {
                    $0.connectionKey == key && $0.chatID == chatID
                }
            )
            descriptor.fetchLimit = 1
            let count = try modelContext.fetchCount(descriptor)
            chat.hasMoreHistory = count > 0
        } catch {
            print("[ChatHistory] checkArchiveAvailability failed:", error)
        }
    }

    func loadArchivedChatMessages(for chat: Chat, before date: Date, limit: Int = 100) -> (messages: [ChatEvent], hasMore: Bool) {
        guard let modelContext, let key = persistenceKey() else { return ([], false) }
        let chatID = chat.id
        do {
            var descriptor = FetchDescriptor<StoredChatMessage>(
                predicate: #Predicate<StoredChatMessage> {
                    $0.connectionKey == key && $0.chatID == chatID && $0.date < date
                },
                sortBy: [SortDescriptor(\StoredChatMessage.date, order: .reverse)]
            )
            descriptor.fetchLimit = limit + 1
            let results = try modelContext.fetch(descriptor)
            let hasMore = results.count > limit
            let batch = Array((hasMore ? Array(results.prefix(limit)) : results).reversed())
            let events = batch.map { stored -> ChatEvent in
                let user = User(
                    id: stored.senderUserID,
                    nick: stored.senderNick,
                    icon: stored.senderIcon ?? Data(),
                    idle: false
                )
                user.color = stored.senderColor
                user.origin = stored.senderOrigin
                let event = ChatEvent(
                    chat: chat,
                    user: user,
                    type: ChatEventType(rawStorageValue: stored.type),
                    text: stored.text,
                    date: stored.date
                )
                event.isFromCurrentUser = stored.isFromCurrentUser
                markIfHidden(event)
                return event
            }
            return (events, hasMore)
        } catch {
            print("[ChatHistory] loadArchivedChatMessages failed:", error)
            return ([], false)
        }
    }

    func searchArchivedMessages(for chat: Chat, matching query: String, limit: Int = 200) -> [ChatEvent] {
        guard let modelContext, let key = persistenceKey() else { return [] }
        let chatID = chat.id
        do {
            let descriptor = FetchDescriptor<StoredChatMessage>(
                predicate: #Predicate<StoredChatMessage> {
                    $0.connectionKey == key && $0.chatID == chatID
                },
                sortBy: [SortDescriptor(\StoredChatMessage.date, order: .forward)]
            )
            let results = try modelContext.fetch(descriptor)
            let matched = results.filter {
                ($0.senderNick.localizedStandardContains(query) || $0.text.localizedStandardContains(query))
                    && ($0.isFromCurrentUser || !hidesSomebody || !hiddenPeople.hides(nick: $0.senderNick, origin: $0.senderOrigin))
            }
            return matched.prefix(limit).map { stored in
                let user = User(
                    id: stored.senderUserID,
                    nick: stored.senderNick,
                    icon: stored.senderIcon ?? Data(),
                    idle: false
                )
                user.color = stored.senderColor
                user.origin = stored.senderOrigin
                let event = ChatEvent(
                    chat: chat,
                    user: user,
                    type: ChatEventType(rawStorageValue: stored.type),
                    text: stored.text,
                    date: stored.date
                )
                event.isFromCurrentUser = stored.isFromCurrentUser
                return event
            }
        } catch {
            print("[ChatHistory] searchArchivedMessages failed:", error)
            return []
        }
    }

    private func onlineUser(withID userID: UInt32) -> User? {
        peopleHere.first(where: { $0.id == userID })
    }

    func resolvedRecipientUserID(for conversation: MessageConversation) -> UInt32? {
        let found = connectedUserID(of: conversation)
        if let found, conversation.participantUserID != found { conversation.participantUserID = found }
        return found
    }

    /// The number, in this session, of the person a conversation is with.
    private func connectedUserID(of conversation: MessageConversation) -> UInt32? {
        guard conversation.kind == .direct, conversation.participantNick != nil else { return nil }

        // Check cached ID — but reject if it's our own ID (stale from a previous session)
        if let knownID = conversation.participantUserID,
           knownID != userID,
           onlineUser(withID: knownID) != nil {
            return knownID
        }

        let candidates = candidates(for: conversation)
        // A conversation linked to an account must not go to someone who took the same nick:
        // only the account counts, once the server told it.
        if let login = conversation.participantLogin {
            return candidates.first { $0.login.caseInsensitiveCompare(login) == .orderedSame }?.id
        }
        // The same person appears once per chat joined. If several people share the nick, do not guess.
        return candidates.count == 1 ? candidates[0].id : nil
    }

    // MARK: -

    func send(_ message: P7Message) async throws -> P7Message? {
        guard connection != nil else {
            throw AsyncConnectionError.notConnected
        }

        do {
            return try await connectionController.socketClient.send(message, on: id)
        } catch {
            throw normalizedRequestError(error)
        }
    }

    /// For the requests the application makes by itself. That the connection is gone is already
    /// told to the user, who asked for nothing here.
    func reportUnlessDisconnected(_ error: Error) {
        if case AsyncConnectionError.notConnected = error { return }
        lastError = error
    }

    // MARK: -

    func getUserInfo(_ userID: UInt32) {
        Task {
            showInfosUserID = userID
            await refreshUserInfo(userID, openPopover: true)
        }
    }

    func refreshUserInfo(_ userID: UInt32, openPopover: Bool = false, silent: Bool = false) async {
        let message = P7Message(withName: "wired.user.get_info", spec: spec)
        message.addParameter(field: "wired.user.id", value: userID)

        do {
            if let response = try await send(message), response.name == "wired.user.info" {
                await connectionController.updateUserInfo(from: response, in: self)
                if openPopover && !showInfos {
                    showInfos = true
                }
            }
        } catch let error {
            if !silent { reportUnlessDisconnected(error) }
        }
    }

    func disconnectUser(userID: UInt32, reason: String) async throws {
        let message = P7Message(withName: "wired.user.disconnect_user", spec: spec)
        message.addParameter(field: "wired.user.id", value: userID)
        message.addParameter(field: "wired.user.disconnect_message", value: reason)
        _ = try await send(message)
    }

    func fetchMonitoredUsers() async throws -> [MonitoredUser] {
        let message = P7Message(withName: "wired.user.get_users", spec: spec)
        let connection = try requireAsyncConnection()

        do {
            var users: [MonitoredUser] = []

            for try await response in try connection.sendAndWaitMany(message) {
                switch response.name {
                case "wired.user.user_list":
                    guard let user = monitoredUser(from: response) else { continue }
                    users.append(user)

                case "wired.error":
                    throw WiredError(message: response)

                default:
                    continue
                }
            }

            return users.sorted { lhs, rhs in
                if lhs.isDownloading != rhs.isDownloading {
                    return lhs.isDownloading && !rhs.isDownloading
                }

                if lhs.isUploading != rhs.isUploading {
                    return lhs.isUploading && !rhs.isUploading
                }

                return lhs.nick.localizedCaseInsensitiveCompare(rhs.nick) == .orderedAscending
            }
        } catch {
            throw normalizedRequestError(error)
        }
    }

    /// The server gives the end of a ban back to the second, and lifts a ban only for the very
    /// date it kept: one with a fraction of a second could not be lifted any more.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    func banUser(userID: UInt32, reason: String, expirationDate: Date?) async throws {
        let message = P7Message(withName: "wired.user.ban_user", spec: spec)
        message.addParameter(field: "wired.user.id", value: userID)
        message.addParameter(field: "wired.user.disconnect_message", value: reason)
        if let expirationDate {
            message.addParameter(field: "wired.banlist.expiration_date", value: Self.wholeSeconds(expirationDate))
        }
        _ = try await send(message)
    }

    func kickUser(chatID: UInt32, userID: UInt32, reason: String) async throws {
        let message = P7Message(withName: "wired.chat.kick_user", spec: spec)
        message.addParameter(field: "wired.chat.id", value: chatID)
        message.addParameter(field: "wired.user.id", value: userID)
        message.addParameter(field: "wired.user.disconnect_message", value: reason)
        _ = try await send(message)
    }

    private func monitoredUser(from message: P7Message) -> MonitoredUser? {
        guard
            let id = message.uint32(forField: "wired.user.id"),
            let nick = message.string(forField: "wired.user.nick"),
            let icon = message.data(forField: "wired.user.icon"),
            let idle = message.bool(forField: "wired.user.idle")
        else {
            return nil
        }

        let activeTransfer: UserActiveTransfer?
        if let rawType = message.enumeration(forField: "wired.transfer.type")
            ?? message.uint32(forField: "wired.transfer.type"),
           let type = UserActiveTransferType(rawValue: rawType),
           let path = message.string(forField: "wired.file.path") {
            activeTransfer = UserActiveTransfer(
                type: type,
                path: path,
                dataSize: message.uint64(forField: "wired.transfer.data_size") ?? 0,
                rsrcSize: message.uint64(forField: "wired.transfer.rsrc_size") ?? 0,
                transferred: message.uint64(forField: "wired.transfer.transferred") ?? 0,
                speed: message.uint32(forField: "wired.transfer.speed") ?? 0,
                queuePosition: Int(message.uint32(forField: "wired.transfer.queue_position") ?? 0)
            )
        } else {
            activeTransfer = nil
        }

        return MonitoredUser(
            id: id,
            nick: nick,
            status: message.string(forField: "wired.user.status"),
            icon: icon,
            idle: idle,
            color: message.enumeration(forField: "wired.account.color")
                ?? message.uint32(forField: "wired.account.color")
                ?? 0,
            idleTime: message.date(forField: "wired.user.idle_time"),
            activeTransfer: activeTransfer
        )
    }

    func fetchBans() async throws -> [BanListEntry] {
        let message = P7Message(withName: "wired.banlist.get_bans", spec: spec)
        let connection = try requireAsyncConnection()

        do {
            let stream = try connection.sendAndWaitMany(message)
            var bans: [BanListEntry] = []

            for try await response in stream {
                guard response.name == "wired.banlist.list" else { continue }
                guard let ipPattern = response.string(forField: "wired.banlist.ip") else { continue }

                bans.append(
                    BanListEntry(
                        ipPattern: ipPattern,
                        expirationDate: response.date(forField: "wired.banlist.expiration_date")
                    )
                )
            }

            return bans.sorted {
                switch ($0.expirationDate, $1.expirationDate) {
                case let (lhs?, rhs?):
                    if lhs != rhs { return lhs < rhs }
                case (nil, .some):
                    return true
                case (.some, nil):
                    return false
                default:
                    break
                }

                return $0.ipPattern.localizedStandardCompare($1.ipPattern) == .orderedAscending
            }
        } catch {
            throw normalizedRequestError(error)
        }
    }

    func addBan(ipPattern: String, expirationDate: Date?) async throws {
        let message = P7Message(withName: "wired.banlist.add_ban", spec: spec)
        message.addParameter(field: "wired.banlist.ip", value: ipPattern)
        if let expirationDate {
            message.addParameter(field: "wired.banlist.expiration_date", value: Self.wholeSeconds(expirationDate))
        }
        _ = try await send(message)
    }

    func deleteBan(ipPattern: String, expirationDate: Date?) async throws {
        let message = P7Message(withName: "wired.banlist.delete_ban", spec: spec)
        message.addParameter(field: "wired.banlist.ip", value: ipPattern)
        if let expirationDate {
            message.addParameter(field: "wired.banlist.expiration_date", value: expirationDate)
        }
        _ = try await send(message)
    }

    func fetchFirstEventTime() async throws -> Date {
        let message = P7Message(withName: "wired.event.get_first_time", spec: spec)

        do {
            guard let response = try await send(message) else {
                return Date(timeIntervalSince1970: 0)
            }

            guard response.name == "wired.event.first_time" else {
                return Date(timeIntervalSince1970: 0)
            }

            return response.date(forField: "wired.event.first_time") ?? Date(timeIntervalSince1970: 0)
        } catch {
            throw normalizedRequestError(error)
        }
    }

    func fetchCurrentEvents(limit: UInt32 = 1000) async throws -> [WiredServerEventRecord] {
        let message = P7Message(withName: "wired.event.get_events", spec: spec)
        message.addParameter(field: "wired.event.last_event_count", value: limit)
        return try await fetchEvents(using: message)
    }

    func fetchArchivedEvents(from fromTime: Date, numberOfDays: UInt32 = 7) async throws -> [WiredServerEventRecord] {
        let message = P7Message(withName: "wired.event.get_events", spec: spec)
        message.addParameter(field: "wired.event.from_time", value: fromTime)
        message.addParameter(field: "wired.event.number_of_days", value: numberOfDays)
        return try await fetchEvents(using: message)
    }

    func subscribeToEvents() async throws {
        let message = P7Message(withName: "wired.event.subscribe", spec: spec)
        _ = try await send(message)
    }

    func unsubscribeFromEvents() async throws {
        let message = P7Message(withName: "wired.event.unsubscribe", spec: spec)
        _ = try await send(message)
    }

    func deleteEvents(from fromTime: Date?, to toTime: Date?) async throws {
        let message = P7Message(withName: "wired.event.delete_events", spec: spec)
        if let fromTime {
            message.addParameter(field: "wired.event.from_time", value: fromTime)
        }
        if let toTime {
            message.addParameter(field: "wired.event.to_time", value: toTime)
        }
        _ = try await send(message)
    }

    private func fetchEvents(using message: P7Message) async throws -> [WiredServerEventRecord] {
        let connection = try requireAsyncConnection()

        do {
            let stream = try connection.sendAndWaitMany(message)
            var events: [WiredServerEventRecord] = []

            for try await response in stream {
                guard response.name == "wired.event.event_list" else { continue }
                guard let event = WiredServerEventRecord(message: response) else { continue }
                events.append(event)
            }

            return events
        } catch {
            throw normalizedRequestError(error)
        }
    }

    // MARK: - Log (wired.log.*)

    /// Fetch the server log buffer via `wired.log.get_log`.
    func fetchLog() async throws -> [WiredLogEntry] {
        let connection = try requireAsyncConnection()

        do {
            let request = P7Message(withName: "wired.log.get_log", spec: spec)
            let stream  = try connection.sendAndWaitMany(request)
            var entries: [WiredLogEntry] = []

            for try await response in stream {
                guard response.name == "wired.log.list" else { continue }
                guard let entry = WiredLogEntry(message: response) else { continue }
                entries.append(entry)
            }

            return entries
        } catch {
            throw normalizedRequestError(error)
        }
    }

    /// Subscribe to live log broadcasts (`wired.log.subscribe`).
    func subscribeToLog() async throws {
        let message = P7Message(withName: "wired.log.subscribe", spec: spec)
        _ = try await send(message)
    }

    /// Unsubscribe from live log broadcasts (`wired.log.unsubscribe`).
    func unsubscribeFromLog() async throws {
        let message = P7Message(withName: "wired.log.unsubscribe", spec: spec)
        _ = try await send(message)
    }

    // MARK: -

    func sendChatMessage(_ chatID: UInt32, _ text: String, attachments: [ChatDraftAttachment] = []) async throws -> P7Message? {
        if text.starts(with: "/") {
            if !attachments.isEmpty {
                throw WiredError(withTitle: "Attachment", message: "Attachments are currently supported only for regular chat messages.")
            }

            if let local = ChatCommand.parse(text), local.isLocal {
                await MainActor.run {
                    switch local {
                    case .clear: self.clearChat(chatID)
                    case .help: self.postLocalChatNotice(ChatCommand.helpText, chatID: chatID)
                    case .stats: self.postLocalChatNotice(self.serverStatsText(), chatID: chatID)
                    default: break
                    }
                }
                return nil
            }

#if DEBUG
            if text == "/generate" {
                await MainActor.run { self.generateDebugMessages(chatID) }
                return nil
            }
#endif

            if let message = self.chatCommand(chatID, text) {
                switch ChatCommand.parse(text) {
                case .status, .afk:
                    try await connectionController.socketClient.post(message, on: id)
                    return nil
                default: break
                }
                return try await sendToChat(message, message.uint32(forField: "wired.chat.id").flatMap { self.chat(withID: $0) })
            }
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty || !attachments.isEmpty else { return nil }

            try ChatDraftAttachment.validateDraftCollection(attachments)

            var attachmentIDs: [String] = []
            attachmentIDs.reserveCapacity(attachments.count)

            for attachment in attachments {
                attachmentIDs.append(try await uploadChatAttachment(attachment, toChatID: chatID))
            }

            let message = P7Message(withName: "wired.chat.send_say", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            message.addParameter(field: "wired.chat.say", value: trimmed)
            if !attachmentIDs.isEmpty {
                message.addParameter(field: "wired.attachment.ids", value: attachmentIDs)
            }
            return try await sendToChat(message, chat(withID: chatID))
        }

        return nil
    }

    func addChatDraftAttachment(_ fileURL: URL, for chatID: UInt32) throws {
        let attachment = try ChatDraftAttachment(fileURL: fileURL)
        var attachments = chatDraftAttachments[chatID] ?? []

        guard !attachments.contains(where: { $0.fileURL == attachment.fileURL }) else { return }

        attachments.append(attachment)
        try ChatDraftAttachment.validateDraftCollection(attachments)
        chatDraftAttachments[chatID] = attachments
    }

    func removeChatDraftAttachment(_ attachment: ChatDraftAttachment, for chatID: UInt32) {
        guard var attachments = chatDraftAttachments[chatID] else { return }

        attachments.removeAll { $0.id == attachment.id }

        if attachments.isEmpty {
            chatDraftAttachments.removeValue(forKey: chatID)
        } else {
            chatDraftAttachments[chatID] = attachments
        }
    }

    /// The files leave the field with the text: left there while they are sent, Return pressed again
    /// sent them twice.
    func takeChatDraftAttachments(for chatID: UInt32) -> [ChatDraftAttachment] {
        chatDraftAttachments.removeValue(forKey: chatID) ?? []
    }

    func takeMessageDraftAttachments(for conversationID: UUID) -> [ChatDraftAttachment] {
        messageDraftAttachments.removeValue(forKey: conversationID) ?? []
    }

    /// What could not be sent comes back before what has been written since, which is kept.
    static func draft(givenBack text: String, before current: String?) -> String? {
        let parts = [text, current ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    func giveBackDraft(_ text: String, files: [ChatDraftAttachment], toChat chatID: UInt32) {
        chatDrafts[chatID] = Self.draft(givenBack: text, before: chatDrafts[chatID])
        if !files.isEmpty { chatDraftAttachments[chatID] = files + (chatDraftAttachments[chatID] ?? []) }
    }

    func giveBackDraft(_ text: String, files: [ChatDraftAttachment], to conversationID: UUID) {
        messageDrafts[conversationID] = Self.draft(givenBack: text, before: messageDrafts[conversationID])
        if !files.isEmpty { messageDraftAttachments[conversationID] = files + (messageDraftAttachments[conversationID] ?? []) }
    }

    func addMessageDraftAttachment(_ fileURL: URL, for conversationID: UUID) throws {
        let attachment = try ChatDraftAttachment(fileURL: fileURL)
        var attachments = messageDraftAttachments[conversationID] ?? []

        guard !attachments.contains(where: { $0.fileURL == attachment.fileURL }) else { return }

        attachments.append(attachment)
        try ChatDraftAttachment.validateDraftCollection(attachments)
        messageDraftAttachments[conversationID] = attachments
    }

    func removeMessageDraftAttachment(_ attachment: ChatDraftAttachment, for conversationID: UUID) {
        guard var attachments = messageDraftAttachments[conversationID] else { return }

        attachments.removeAll { $0.id == attachment.id }

        if attachments.isEmpty {
            messageDraftAttachments.removeValue(forKey: conversationID)
        } else {
            messageDraftAttachments[conversationID] = attachments
        }
    }

    func imageData(for attachment: ChatAttachmentDescriptor) async throws -> Data {
        if attachment.inlinePreview {
            do {
                return try await previewData(for: attachment)
            } catch let error as AttachmentGone {
                throw error
            } catch {
                return try await downloadChatAttachmentData(attachment)
            }
        }

        return try await downloadChatAttachmentData(attachment)
    }

    /// Sends a request about an attachment, and tells apart one the server no longer has.
    private func askForAttachment(_ message: P7Message) async throws -> P7Message? {
        do {
            let response = try await send(message)
            if let response, response.name == "wired.error" {
                if AttachmentGone.told(by: response.string(forField: "wired.error.string")) { throw AttachmentGone() }
                throw WiredError(message: response)
            }
            return response
        } catch let error as WiredError where AttachmentGone.told(by: error.message) {
            // `send` has made a `WiredError` of the answer of the server.
            throw AttachmentGone()
        }
    }

    func previewData(for attachment: ChatAttachmentDescriptor) async throws -> Data {
        // The whole picture is worth more than its preview.
        if let known = await AttachmentStore.shared.data(sha256: attachment.sha256) { return known }
        if let known = await AttachmentStore.shared.preview(of: attachment.id) { return known }
        let message = P7Message(withName: "wired.attachment.get_preview", spec: spec)
        message.addParameter(field: "wired.attachment.id", value: attachment.id)

        guard let response = try await askForAttachment(message) else {
            throw WiredError(withTitle: "Attachment", message: "No preview response from server.")
        }

        guard response.name == "wired.attachment.preview",
              let data = response.data(forField: "wired.attachment.data") else {
            throw WiredError(withTitle: "Attachment", message: "Invalid preview response from server.")
        }

        await AttachmentStore.shared.keepPreview(data, of: attachment.id)
        return data
    }

    func downloadChatAttachmentData(_ attachment: ChatAttachmentDescriptor) async throws -> Data {
        if let known = await AttachmentStore.shared.data(sha256: attachment.sha256) { return known }
        var offset: UInt64 = 0
        var collected = Data()
        var isComplete = false

        while !isComplete {
            let message = P7Message(withName: "wired.attachment.get_data", spec: spec)
            message.addParameter(field: "wired.attachment.id", value: attachment.id)
            message.addParameter(field: "wired.attachment.offset", value: offset)
            message.addParameter(field: "wired.attachment.length", value: UInt32(256 * 1024))

            guard let response = try await askForAttachment(message) else {
                throw WiredError(withTitle: "Attachment", message: "No data response from server.")
            }

            guard response.name == "wired.attachment.data",
                  let chunk = response.data(forField: "wired.attachment.data") else {
                throw WiredError(withTitle: "Attachment", message: "Invalid attachment data response from server.")
            }

            collected.append(chunk)
            offset += UInt64(chunk.count)
            isComplete = response.bool(forField: "wired.attachment.complete") ?? false
        }

        await AttachmentStore.shared.keep(collected, sha256: attachment.sha256)
        return collected
    }

    private enum AttachmentUploadScope {
        case chat(UInt32)
        case direct(UInt32)
        case board(String)
        case thread(String)
        case post(String)
    }

    private func uploadAttachment(
        _ attachment: ChatDraftAttachment,
        scope: AttachmentUploadScope
    ) async throws -> String {
        let data = try Data(contentsOf: attachment.fileURL)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        let create = P7Message(withName: "wired.attachment.create", spec: spec)
        switch scope {
        case .chat(let chatID):
            create.addParameter(field: "wired.chat.id", value: chatID)
        case .direct(let userID):
            create.addParameter(field: "wired.user.id", value: userID)
        case .board(let boardPath):
            create.addParameter(field: "wired.board.board", value: boardPath)
        case .thread(let threadUUID):
            create.addParameter(field: "wired.board.thread", value: threadUUID)
        case .post(let postUUID):
            create.addParameter(field: "wired.board.post", value: postUUID)
        }
        create.addParameter(field: "wired.attachment.name", value: attachment.fileName)
        create.addParameter(field: "wired.attachment.media_type", value: attachment.mediaType)
        create.addParameter(field: "wired.attachment.size", value: UInt64(data.count))
        create.addParameter(field: "wired.attachment.sha256", value: digest)

        guard let createResponse = try await send(create) else {
            throw WiredError(withTitle: "Attachment", message: "No response from server while creating attachment.")
        }

        if createResponse.name == "wired.error" {
            throw WiredError(message: createResponse)
        }

        guard createResponse.name == "wired.attachment.created",
              let attachmentID = createResponse.uuid(forField: "wired.attachment.id") else {
            throw WiredError(withTitle: "Attachment", message: "Invalid attachment creation response from server.")
        }

        var offset = 0
        let chunkSize = 256 * 1024

        while offset < data.count {
            let upperBound = min(offset + chunkSize, data.count)
            let chunk = data.subdata(in: offset..<upperBound)

            let upload = P7Message(withName: "wired.attachment.upload", spec: spec)
            upload.addParameter(field: "wired.attachment.id", value: attachmentID)
            upload.addParameter(field: "wired.attachment.offset", value: UInt64(offset))
            upload.addParameter(field: "wired.attachment.data", value: chunk)

            if let uploadResponse = try await send(upload), uploadResponse.name == "wired.error" {
                throw WiredError(message: uploadResponse)
            }

            offset = upperBound
        }

        let complete = P7Message(withName: "wired.attachment.complete", spec: spec)
        complete.addParameter(field: "wired.attachment.id", value: attachmentID)

        guard let completeResponse = try await send(complete) else {
            throw WiredError(withTitle: "Attachment", message: "No completion response from server.")
        }

        if completeResponse.name == "wired.error" {
            throw WiredError(message: completeResponse)
        }

        guard completeResponse.name == "wired.attachment.completed" else {
            throw WiredError(withTitle: "Attachment", message: "Invalid attachment completion response from server.")
        }

        // One's own file never has to come back from the server.
        await AttachmentStore.shared.keep(data, sha256: digest)
        sentDigests[attachmentID.lowercased()] = digest
        return attachmentID
    }

    private func resolvedBoardMessagePayload(
        text: String,
        attachments: [ComposerAttachmentItem],
        uploadScope: AttachmentUploadScope
    ) async throws -> (text: String, attachmentIDs: [String], descriptors: [ChatAttachmentDescriptor]) {
        try ComposerAttachmentItem.validateCollection(attachments)

        let remoteDescriptors = attachments.compactMap(\.descriptor)
        let localDrafts = attachments.compactMap(\.draftAttachment)

        var attachmentIDs = remoteDescriptors.map(\.id)
        attachmentIDs.reserveCapacity(attachments.count)

        var draftIDMap: [String: String] = [:]
        draftIDMap.reserveCapacity(localDrafts.count)

        for attachment in localDrafts {
            let attachmentID = try await uploadAttachment(attachment, scope: uploadScope)
            attachmentIDs.append(attachmentID)
            draftIDMap[attachment.id.uuidString.lowercased()] = attachmentID
        }

        let descriptors = attachments.map { attachment -> ChatAttachmentDescriptor in
            switch attachment {
            case .remote(let descriptor):
                return descriptor
            case .local(let draft):
                let resolvedID = draftIDMap[draft.id.uuidString.lowercased()] ?? ""
                return ChatAttachmentDescriptor(
                    id: resolvedID,
                    name: draft.fileName,
                    mediaType: draft.mediaType,
                    size: draft.size,
                    sha256: sentDigests[resolvedID.lowercased()] ?? "",
                    inlinePreview: draft.isImage,
                    width: nil,
                    height: nil
                )
            }
        }

        let resolvedText = text
            .resolvingDraftAttachmentReferences(using: draftIDMap)
            .removingUnboundAttachmentReferences(allowedAttachmentIDs: Set(attachmentIDs.map { $0.lowercased() }))
        return (resolvedText, attachmentIDs, descriptors)
    }

    private func uploadChatAttachment(_ attachment: ChatDraftAttachment, toChatID chatID: UInt32) async throws -> String {
        try await uploadAttachment(attachment, scope: .chat(chatID))
    }

    private func uploadPrivateMessageAttachment(_ attachment: ChatDraftAttachment, toUserID userID: UInt32) async throws -> String {
        try await uploadAttachment(attachment, scope: .direct(userID))
    }

    @MainActor
    private func clearChat(_ chatID: UInt32) {
        guard let chat = chat(withID: chatID) else { return }
        chat.messages.removeAll()
        chat.clearAllTyping()
    }

    /// A line only this window shows, in the style of the events: the answer to a local command.
    @MainActor
    private func postLocalChatNotice(_ text: String, chatID: UInt32) {
        guard let chat = chat(withID: chatID) else { return }
        let user = User(id: 0, nick: "Wired", icon: Data(), idle: false)
        chat.messages.append(ChatEvent(chat: chat, user: user, type: .event, text: text))
    }

    @MainActor
    private func serverStatsText() -> String {
        guard let serverInfo else {
            return NSLocalizedString("Server statistics are not available yet.", comment: "")
        }
        return ChatCommand.statsText(
            serverName: serverInfo.serverName,
            serverVersion: serverInfo.serverVersion,
            filesCount: serverInfo.filesCount,
            filesSize: serverInfo.filesSize,
            startTime: serverInfo.startTime
        )
    }

    @MainActor
    private func generateDebugMessages(_ chatID: UInt32) {
        guard let chat = chat(withID: chatID) else { return }

        let sender = chat.users.first(where: { $0.id == userID })
            ?? User(id: userID, nick: "Debug", icon: Data(), idle: false)
        let others = chat.users.filter { $0.id != userID }

        let words = [
            "lorem", "ipsum", "dolor", "sit", "amet", "consectetur",
            "adipiscing", "elit", "sed", "do", "eiusmod", "tempor",
            "incididunt", "ut", "labore", "et", "dolore", "magna",
            "aliqua", "enim", "ad", "minim", "veniam", "quis",
            "nostrud", "exercitation", "ullamco", "laboris", "nisi"
        ]

        var date = Date().addingTimeInterval(-Double(100 * 35))

        for i in 0..<100 {
            let wordCount = Int.random(in: 3...14)
            let text = (0..<wordCount).map { _ in words.randomElement()! }.joined(separator: " ")
            let user: User = (i % 3 == 0) ? (others.randomElement() ?? sender) : sender
            let event = ChatEvent(chat: chat, user: user, type: .say, text: text)
            event.date = date
            date = date.addingTimeInterval(Double.random(in: 15...60))
            chat.messages.append(event)
        }
    }

    // MARK: - Chat Messages

    func joinChat(_ chatID: UInt32) async throws {
        let message = P7Message(withName: "wired.chat.join_chat", spec: spec)

        message.addParameter(field: "wired.chat.id", value: chatID)

        try await sendToChat(message, chat(withID: chatID))
    }

    func leaveChat(_ chatID: UInt32) async throws {
        let message = P7Message(withName: "wired.chat.leave_chat", spec: spec)

        message.addParameter(field: "wired.chat.id", value: chatID)

        let response = try await self.send(message)

        // Keep server as source of truth: update local state only on explicit success.
        if response?.name == "wired.okay",
           let chat = chat(withID: chatID) {
            if chat.isPrivate {
                removePrivateChat(chatID)
            } else {
                chat.joined = false
                chat.users.removeAll()
                forgetReturn(to: chatID)

                if selectedChatID == chatID {
                    selectedChatID = 1
                }
            }
        }
    }

    @discardableResult
    func createPrivateChat() async throws -> UInt32 {
        let message = P7Message(withName: "wired.chat.create_chat", spec: spec)
        guard let response = try await self.send(message) else {
            throw WiredError(withTitle: "Private Chat", message: "No response from server.")
        }

        if response.name == "wired.error" {
            throw WiredError(message: response)
        }

        guard response.name == "wired.chat.chat_created",
              let chatID = response.uint32(forField: "wired.chat.id") else {
            throw WiredError(withTitle: "Private Chat", message: "Invalid server response.")
        }

        if chat(withID: chatID) == nil {
            appendPrivateChat(Chat(id: chatID, name: "Private Chat", isPrivate: true))
        }

        selectedChatID = chatID

        try await joinChat(chatID)
        _ = await waitForChatJoin(chatID, timeout: 2.0)
        return chatID
    }

    func createPrivateChat(inviting userID: UInt32) async throws {
        let chatID = try await createPrivateChat()
        try await inviteUserToPrivateChat(userID: userID, chatID: chatID)
    }

    func inviteUserToPrivateChat(userID: UInt32, chatID: UInt32) async throws {
        let message = P7Message(withName: "wired.chat.invite_user", spec: spec)
        message.addParameter(field: "wired.chat.id", value: chatID)
        message.addParameter(field: "wired.user.id", value: userID)

        if let response = try await send(message), response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }

    func acceptPendingChatInvitation() {
        guard let invitation = pendingChatInvitation else { return }

        Task { @MainActor in
            do {
                try await joinChat(invitation.chatID)
                // Only once the chat is there: a list asked to select a row it does not have
                // gives the selection back, and the two can argue without end.
                if chat(withID: invitation.chatID) != nil {
                    selectedTab = .chats
                    selectedChatID = invitation.chatID
                }
            } catch {
                lastError = error
            }
        }

        pendingChatInvitation = nil
    }

    func declinePendingChatInvitation() {
        guard let invitation = pendingChatInvitation else { return }

        Task {
            do {
                let message = P7Message(withName: "wired.chat.decline_invitation", spec: spec)
                message.addParameter(field: "wired.chat.id", value: invitation.chatID)
                message.addParameter(field: "wired.user.id", value: invitation.inviterUserID)

                if let response = try await send(message), response.name == "wired.error" {
                    lastError = WiredError(message: response)
                }
            } catch {
                lastError = error
            }
        }

        pendingChatInvitation = nil
    }

    func refreshPrivateChatName(_ chat: Chat) {
        guard chat.isPrivate else { return }

        let others = chat.users
            .filter { $0.id != userID }
            .map { $0.nick }
            .sorted()

        chat.name = others.isEmpty ? "Private Chat" : others.joined(separator: ", ")
    }

    private func waitForChatJoin(_ chatID: UInt32, timeout: TimeInterval) async -> Bool {
        let end = Date().addingTimeInterval(timeout)

        while Date() < end {
            if let chat = chat(withID: chatID), chat.joined {
                return true
            }

            try? await Task.sleep(for: .milliseconds(100))
        }

        return false
    }

    func deletePublicChat(_ chatID: UInt32) async throws {
        let message = P7Message(withName: "wired.chat.delete_public_chat", spec: spec)

        message.addParameter(field: "wired.chat.id", value: chatID)

        _ = try await self.send(message)
    }

    func setChatTopic(_ chatID: UInt32, topic: String) async throws {
        let message = P7Message(withName: "wired.chat.set_topic", spec: spec)

        message.addParameter(field: "wired.chat.id", value: chatID)
        message.addParameter(field: "wired.chat.topic.topic", value: topic)

        _ = try await self.send(message)
    }

    // MARK: - User Status Messages

    func setNickMessage(_ nick: String) -> P7Message? {
        let message = P7Message(withName: "wired.user.set_nick", spec: spec)
        message.addParameter(field: "wired.user.nick", value: nick)

        return message
    }

    /// Changes the nickname here because the settings of the application changed. A server may keep
    /// the one of the account: the user is told, or they would believe they go by the new one.
    func changeNick(to nick: String) async {
        // The field of the settings, being emptied before a new one is typed.
        guard !nick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let message = setNickMessage(nick), connection != nil else { return }
        do {
            _ = try await connectionController.socketClient.send(message, on: id)
        } catch where isRefused(error) {
            lastError = WiredError(
                withTitle: NSLocalizedString("Nickname Not Changed", comment: "Error title"),
                message: String(
                    format: NSLocalizedString("%@ does not let this account change its nickname. The others still see the former one.", comment: "Name of a server"),
                    serverInfo?.serverName ?? NSLocalizedString("This server", comment: "In place of the name of a server")
                )
            )
        } catch {
            reportUnlessDisconnected(normalizedRequestError(error))
        }
    }

    func setStatusMessage(_ status: String) -> P7Message? {
        let message = P7Message(withName: "wired.user.set_status", spec: spec)
        message.addParameter(field: "wired.user.status", value: status)

        return message
    }

    func setIconMessage(_ icon: Data) -> P7Message? {
        let message = P7Message(withName: "wired.user.set_icon", spec: spec)

        message.addParameter(field: "wired.user.icon", value: icon)

        return message
    }

    // MARK: -

    private func chatCommand(_ chatID: UInt32, _ command: String) -> P7Message? {
        let comps = command.split(separator: " ", maxSplits: 1)
        guard let cmd = ChatCommand(rawValue: String(comps[0])) else { return nil }

        switch cmd {
        case .me:
            let value = command.deletingPrefix(String(comps[0]) + " ")
            guard !value.isEmpty, value != String(comps[0]) else { return nil }
            let message = P7Message(withName: "wired.chat.send_me", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            message.addParameter(field: "wired.chat.me", value: value)
            return message

        case .nick:
            let value = command.deletingPrefix(String(comps[0]) + " ")
            guard !value.isEmpty, value != String(comps[0]) else { return nil }
            return self.setNickMessage(value)

        case .status:
            let value = command.deletingPrefix(String(comps[0]) + " ")
            guard !value.isEmpty, value != String(comps[0]) else { return nil }
            return self.setStatusMessage(value)

        case .topic:
            let value = command.deletingPrefix(String(comps[0]) + " ")
            guard !value.isEmpty, value != String(comps[0]) else { return nil }
            let message = P7Message(withName: "wired.chat.set_topic", spec: spec)
            message.addParameter(field: "wired.chat.id", value: chatID)
            message.addParameter(field: "wired.chat.topic.topic", value: value)
            return message

        case .broadcast:
            let value = command.deletingPrefix(String(comps[0]) + " ")
            guard !value.isEmpty, value != String(comps[0]) else { return nil }
            let message = P7Message(withName: "wired.message.send_broadcast", spec: spec)
            message.addParameter(field: "wired.message.broadcast", value: value)
            return message

        case .afk:
            let message = P7Message(withName: "wired.user.set_idle", spec: spec)
            message.addParameter(field: "wired.user.idle", value: true)
            return message

        case .clear, .stats, .help:
            // Answered locally, see sendChatMessage.
            return nil
        }
    }

    // MARK: - Board Messages

    func getBoards() async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.get_boards", spec: spec)
            _ = try await send(m)
        }
    }

    func subscribeBoards() async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.subscribe_boards", spec: spec)
            _ = try await send(m)
        }
    }

    func getAllThreads() async throws {
        try await withBoardNetworkActivity {
            allBoardThreadsLoaded = false
            for board in boardsByPath.values {
                board.threadsLoaded = false
                board.threads.removeAll()
            }

            let m = P7Message(withName: "wired.board.get_threads", spec: spec)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }

            allBoardThreadsLoaded = true
            for board in boardsByPath.values {
                board.threadsLoaded = true
            }
        }
    }

    func getThreads(forBoard board: Board) async throws {
        try await withBoardNetworkActivity {
            board.threadsLoaded = false
            board.threads.removeAll()
            let m = P7Message(withName: "wired.board.get_threads", spec: spec)
            m.addParameter(field: "wired.board.board", value: board.path)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }
            board.threadsLoaded = true
        }
    }

    func ensureThreadsLoaded(for board: Board) async {
        guard !board.threadsLoaded else { return }
        try? await getThreads(forBoard: board)
    }

    func getPosts(forThread thread: BoardThread) async throws {
        try await withBoardNetworkActivity {
            thread.isStale = false
            thread.isUnreachable = false
            let m = P7Message(withName: "wired.board.get_thread", spec: spec)
            m.addParameter(field: "wired.board.thread", value: thread.uuid)
            do {
                // Not through `send`, which only keeps the text of an error.
                if let response = try await connectionController.socketClient.send(m, on: id), response.name == "wired.error" {
                    throw AsyncConnectionError.serverError(response)
                }
            } catch {
                if LinkedServerError(error) == .unreachable { thread.isUnreachable = true }
                throw normalizedRequestError(error)
            }
        }
    }

    func clearBoardSearch() {
        boardSearchResults = []
        isSearchingBoards = false
    }

    func searchBoards(query: String, scopeBoardPath: String?) async throws {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let connection = connection as? AsyncConnection else {
            throw WiredError(withTitle: "Board Search", message: "Not connected.")
        }

        guard !trimmed.isEmpty else {
            clearBoardSearch()
            return
        }

        try await withBoardNetworkActivity {
            isSearchingBoards = true
            boardSearchResults = []

            let message = P7Message(withName: "wired.board.search", spec: spec)
            message.addParameter(field: "wired.board.query", value: trimmed)
            if let scopeBoardPath, !scopeBoardPath.isEmpty {
                message.addParameter(field: "wired.board.board", value: scopeBoardPath)
            }

            var results: [BoardSearchResult] = []

            do {
                for try await response in try connection.sendAndWaitMany(message) {
                    try Task.checkCancellation()
                    if response.name == "wired.board.search_list", let result = BoardSearchResult(response) {
                        results.append(result)
                    }
                }
                boardSearchResults = results
                isSearchingBoards = false
            } catch {
                isSearchingBoards = false
                if error is CancellationError {
                    return
                }
                throw error
            }
        }
    }

    func addThread(
        toBoard board: Board,
        subject: String,
        text: String,
        attachments: [ComposerAttachmentItem] = []
    ) async throws {
        try await withBoardNetworkActivity {
            let payload = try await resolvedBoardMessagePayload(
                text: text,
                attachments: attachments,
                uploadScope: .board(board.path)
            )
            let m = P7Message(withName: "wired.board.add_thread", spec: spec)
            m.addParameter(field: "wired.board.board", value: board.path)
            m.addParameter(field: "wired.board.subject", value: subject)
            m.addParameter(field: "wired.board.text", value: payload.text)
            if !payload.attachmentIDs.isEmpty {
                m.addParameter(field: "wired.attachment.ids", value: payload.attachmentIDs)
            }
            try await sendToBoard(m, board)
        }
    }

    func addPost(
        toThread thread: BoardThread,
        text: String,
        attachments: [ComposerAttachmentItem] = []
    ) async throws {
        try await withBoardNetworkActivity {
            let payload = try await resolvedBoardMessagePayload(
                text: text,
                attachments: attachments,
                uploadScope: .thread(thread.uuid)
            )
            let m = P7Message(withName: "wired.board.add_post", spec: spec)
            m.addParameter(field: "wired.board.thread", value: thread.uuid)
            m.addParameter(field: "wired.board.subject", value: thread.subject)
            m.addParameter(field: "wired.board.text", value: payload.text)
            if !payload.attachmentIDs.isEmpty {
                m.addParameter(field: "wired.attachment.ids", value: payload.attachmentIDs)
            }
            try await sendToBoard(m, self.board(path: thread.boardPath))

            // Optimistic append: avoids full reload when the thread is already loaded.
            if thread.postsLoaded {
                let me = onlineUser(withID: userID)
                let localUUID = "local-\(UUID().uuidString.lowercased())"
                let post = BoardPost(
                    uuid: localUUID,
                    threadUUID: thread.uuid,
                    text: payload.text,
                    nick: me?.nick ?? (connection?.nick ?? "Me"),
                    postDate: Date(),
                    icon: me?.icon,
                    isOwn: true,
                    attachments: payload.descriptors
                )
                post.isUnread = false
                thread.posts.append(post)
                pendingLocalPostUUIDByThread[thread.uuid] = localUUID
            }
        }
    }

    func pendingLocalPostUUID(forThread threadUUID: String) -> String? {
        pendingLocalPostUUIDByThread[threadUUID]
    }

    func clearPendingLocalPostUUID(forThread threadUUID: String) {
        pendingLocalPostUUIDByThread.removeValue(forKey: threadUUID)
    }

    func addBoard(
        path: String,
        owner: String,
        ownerRead: Bool,
        ownerWrite: Bool,
        group: String,
        groupRead: Bool,
        groupWrite: Bool,
        everyoneRead: Bool,
        everyoneWrite: Bool
    ) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.add_board", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)
            m.addParameter(field: "wired.board.owner", value: owner)
            m.addParameter(field: "wired.board.owner.read", value: ownerRead)
            m.addParameter(field: "wired.board.owner.write", value: ownerWrite)
            m.addParameter(field: "wired.board.group", value: group)
            m.addParameter(field: "wired.board.group.read", value: groupRead)
            m.addParameter(field: "wired.board.group.write", value: groupWrite)
            m.addParameter(field: "wired.board.everyone.read", value: everyoneRead)
            m.addParameter(field: "wired.board.everyone.write", value: everyoneWrite)

            guard let response = try await send(m) else {
                throw WiredError(withTitle: "Board", message: "No response from server.")
            }

            if response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    func listAccountUserNames() async throws -> [String] {
        guard let connection = connection as? AsyncConnection else {
            throw WiredError(withTitle: "Accounts", message: "Not connected.")
        }

        let message = P7Message(withName: "wired.account.list_users", spec: spec)
        var values: [String] = []

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.user_list",
               let name = response.string(forField: "wired.account.name"),
               !name.isEmpty {
                values.append(name)
            }
        }

        return Array(Set(values)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    /// The user accounts with what the list tells of them: last login and transfers, for the dashboard.
    func fetchUserAccountSummaries() async throws -> [AccountSummary] {
        guard let connection = connection as? AsyncConnection else {
            throw WiredError(withTitle: "Accounts", message: "Not connected.")
        }

        let message = P7Message(withName: "wired.account.list_users", spec: spec)
        var values: [AccountSummary] = []

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            guard response.name == "wired.account.user_list",
                  let name = response.string(forField: "wired.account.name"),
                  !name.isEmpty else { continue }

            values.append(AccountSummary(
                type: .user,
                name: name,
                fullName: response.string(forField: "wired.account.full_name") ?? "",
                comment: response.string(forField: "wired.account.comment") ?? "",
                creationTime: response.date(forField: "wired.account.creation_time"),
                modificationTime: response.date(forField: "wired.account.modification_time"),
                loginTime: response.date(forField: "wired.account.login_time"),
                editedBy: response.string(forField: "wired.account.edited_by") ?? "",
                downloads: response.uint32(forField: "wired.account.downloads") ?? 0,
                uploads: response.uint32(forField: "wired.account.uploads") ?? 0,
                downloadTransferred: response.uint64(forField: "wired.account.download_transferred") ?? 0,
                uploadTransferred: response.uint64(forField: "wired.account.upload_transferred") ?? 0,
                color: response.enumeration(forField: "wired.account.color")
                    ?? response.uint32(forField: "wired.account.color")
                    ?? 0
            ))
        }

        return values
    }

    func listAccountGroupNames() async throws -> [String] {
        guard let connection = connection as? AsyncConnection else {
            throw WiredError(withTitle: "Accounts", message: "Not connected.")
        }

        let message = P7Message(withName: "wired.account.list_groups", spec: spec)
        var values: [String] = []

        for try await response in try connection.sendAndWaitMany(message) {
            if response.name == "wired.error" {
                throw WiredError(message: response)
            }

            if response.name == "wired.account.group_list",
               let name = response.string(forField: "wired.account.name"),
               !name.isEmpty {
                values.append(name)
            }
        }

        return Array(Set(values)).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    /// `board` also gets the answer: the folder of a server that shares no board is in no list of boards.
    func getBoardInfo(path: String, into board: Board? = nil) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.get_board_info", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)

            guard let response = try await send(m) else {
                throw WiredError(withTitle: "Board", message: "No response from server.")
            }

            if response.name == "wired.error" {
                throw WiredError(message: response)
            }
            board?.apply(response)
        }
    }

    func setBoardInfo(
        path: String,
        owner: String,
        ownerRead: Bool,
        ownerWrite: Bool,
        group: String,
        groupRead: Bool,
        groupWrite: Bool,
        everyoneRead: Bool,
        everyoneWrite: Bool
    ) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.set_board_info", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)
            m.addParameter(field: "wired.board.owner", value: owner)
            m.addParameter(field: "wired.board.owner.read", value: ownerRead)
            m.addParameter(field: "wired.board.owner.write", value: ownerWrite)
            m.addParameter(field: "wired.board.group", value: group)
            m.addParameter(field: "wired.board.group.read", value: groupRead)
            m.addParameter(field: "wired.board.group.write", value: groupWrite)
            m.addParameter(field: "wired.board.everyone.read", value: everyoneRead)
            m.addParameter(field: "wired.board.everyone.write", value: everyoneWrite)

            guard let response = try await send(m) else {
                throw WiredError(withTitle: "Board", message: "No response from server.")
            }

            if response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    func deleteThread(_ thread: BoardThread) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.delete_thread", spec: spec)
            m.addParameter(field: "wired.board.thread", value: thread.uuid)
            try await sendToBoard(m, board(path: thread.boardPath), holdsText: false)
        }
    }

    func deletePost(_ post: BoardPost, in thread: BoardThread) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.delete_post", spec: spec)
            m.addParameter(field: "wired.board.post", value: post.uuid)
            // Only its thread says from which server it comes.
            if isFromLinkedServer(thread) { m.addParameter(field: "wired.board.thread", value: thread.uuid) }
            try await sendToBoard(m, board(path: thread.boardPath), holdsText: false)
        }
    }

    func deleteBoard(path: String) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.delete_board", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    func renameBoard(path: String, newPath: String) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.rename_board", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)
            m.addParameter(field: "wired.board.new_board", value: newPath)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    func moveBoard(path: String, newPath: String) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.move_board", spec: spec)
            m.addParameter(field: "wired.board.board", value: path)
            m.addParameter(field: "wired.board.new_board", value: newPath)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    /// The boards to rename for `path` to become `newPath`: itself first, then those under it. The
    /// server knows each by its full path and moves only the one it is told.
    static func boardRenames(from path: String, to newPath: String, among paths: some Sequence<String>) -> [(from: String, to: String)] {
        paths.filter { $0 == path || $0.hasPrefix(path + "/") }.sorted()
            .map { ($0, newPath + $0.dropFirst(path.count)) }
    }

    /// Moves or renames a board and all those under it.
    func moveBoardTree(from path: String, to newPath: String, isRename: Bool = false) async throws {
        let newPath = newPath.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
        guard !newPath.isEmpty, newPath != path else { return }
        guard !newPath.hasPrefix(path + "/") else {
            throw WiredError(withTitle: "Board", message: NSLocalizedString("A board cannot be moved into itself.", comment: ""))
        }
        guard boardsByPath[newPath] == nil else {
            throw WiredError(withTitle: "Board", message: NSLocalizedString("A board with this path already exists.", comment: ""))
        }
        // What a linked server shares is renamed whole: its boards belong to it.
        let concerned = boardsByPath[path]?.isLinkedRoot == true ? [path] : Array(boardsByPath.keys)
        for step in Self.boardRenames(from: path, to: newPath, among: concerned) {
            if isRename {
                try await renameBoard(path: step.from, newPath: step.to)
            } else {
                try await moveBoard(path: step.from, newPath: step.to)
            }
        }
    }

    func editThread(
        _ thread: BoardThread,
        subject: String,
        text: String,
        attachments: [ComposerAttachmentItem] = [],
        sendAttachmentIDs: Bool = true
    ) async throws {
        try await withBoardNetworkActivity {
            let payload = try await resolvedBoardMessagePayload(
                text: text,
                attachments: attachments,
                uploadScope: .thread(thread.uuid)
            )
            let m = P7Message(withName: "wired.board.edit_thread", spec: spec)
            m.addParameter(field: "wired.board.thread", value: thread.uuid)
            m.addParameter(field: "wired.board.subject", value: subject)
            m.addParameter(field: "wired.board.text", value: payload.text)
            // An empty list too: it says that the last file has been taken out.
            if sendAttachmentIDs, !isFromLinkedServer(thread) {
                m.addParameter(field: "wired.attachment.ids", value: payload.attachmentIDs)
            }
            try await sendToBoard(m, board(path: thread.boardPath))
        }
    }

    func moveThread(uuid: String, newBoardPath: String) async throws {
        try await withBoardNetworkActivity {
            let m = P7Message(withName: "wired.board.move_thread", spec: spec)
            m.addParameter(field: "wired.board.thread", value: uuid)
            m.addParameter(field: "wired.board.new_board", value: newBoardPath)
            if let response = try await send(m), response.name == "wired.error" {
                throw WiredError(message: response)
            }
        }
    }

    func editPost(
        _ post: BoardPost,
        in thread: BoardThread?,
        text: String,
        attachments: [ComposerAttachmentItem] = [],
        sendAttachmentIDs: Bool = true
    ) async throws {
        try await withBoardNetworkActivity {
            let payload = try await resolvedBoardMessagePayload(
                text: text,
                attachments: attachments,
                uploadScope: .post(post.uuid)
            )
            let m = P7Message(withName: "wired.board.edit_post", spec: spec)
            m.addParameter(field: "wired.board.post", value: post.uuid)
            m.addParameter(field: "wired.board.subject", value: thread?.subject ?? "")
            m.addParameter(field: "wired.board.text", value: payload.text)
            // An empty list too: it says that the last file has been taken out.
            if sendAttachmentIDs, thread.map(isFromLinkedServer) != true {
                m.addParameter(field: "wired.attachment.ids", value: payload.attachmentIDs)
            }
            if let thread, isFromLinkedServer(thread) { m.addParameter(field: "wired.board.thread", value: thread.uuid) }
            try await sendToBoard(m, thread.flatMap { board(path: $0.boardPath) })
        }
    }

    // MARK: - Unreads

    public func resetUnreads(_ chat: Chat) {
        chat.markRead { isHidden(nick: $0) }
        connectionController.updateNotificationsBadge()
    }

    // MARK: -

    func hasPrivilege(_ privilege: String) -> Bool {
        if let p = privileges[privilege] as? Bool {
            return p
        }
        return false
    }

    // MARK: - Reactions

    /// Fetches the reaction summaries for a post (or a thread body when `post.isThreadBody == true`)
    /// and updates the post's `reactions` and `reactionsLoaded` properties on the main actor.
    func getReactions(forPost post: BoardPost) async throws {
        let connection = try requireAsyncConnection()

        let m = P7Message(withName: "wired.board.get_reactions", spec: spec)
        m.addParameter(field: "wired.board.thread", value: post.threadUUID)
        if !post.isThreadBody {
            m.addParameter(field: "wired.board.post", value: post.uuid)
        }

        var summaries: [BoardReactionSummary] = []
        for try await response in try connection.sendAndWaitMany(m) {
            guard response.name == "wired.board.reaction_list",
                  let emoji = response.string(forField: "wired.board.reaction.emoji"),
                  let count  = response.uint32(forField: "wired.board.reaction.count"),
                  let isOwn  = response.bool(forField: "wired.board.reaction.is_own")
            else { continue }
            let nicksStr = response.string(forField: "wired.board.reaction.nicks") ?? ""
            let nicks = nicksStr.isEmpty ? [] : nicksStr.components(separatedBy: "|")
            summaries.append(BoardReactionSummary(emoji: emoji, count: Int(count), isOwn: isOwn, nicks: nicks))
        }

        post.reactions = summaries
        post.reactionsLoaded = true

        // Mirror emoji list to the parent thread for the thread-list preview.
        if post.isThreadBody {
            thread(uuid: post.threadUUID)?.topReactionEmojis = summaries.map(\.emoji)
        }

        // Apply any reaction animations that arrived while the thread was closed.
        let innerKey = post.isThreadBody ? "body" : post.uuid
        if let pendingEmojis = pendingReactionAnimations[post.threadUUID]?[innerKey],
           !pendingEmojis.isEmpty {
            pendingReactionAnimations[post.threadUUID]?.removeValue(forKey: innerKey)
            // Only animate emojis that are actually present in the loaded reactions.
            let toAnimate = pendingEmojis.filter { e in summaries.contains { $0.emoji == e } }
            guard !toAnimate.isEmpty else { return }
            let capturedPost = post
            Task { @MainActor in
                // Wait for the thread view to finish rendering before shaking.
                try? await Task.sleep(for: .milliseconds(600))
                capturedPost.newReactionEmojis = toAnimate
                try? await Task.sleep(for: .milliseconds(800))
                capturedPost.newReactionEmojis = []
            }
        }
    }

    /// Sends an `add_reaction` toggle request. The server will reply with `reaction_added`
    /// or `reaction_removed` broadcast which `ConnectionController` handles to update state.
    func toggleReaction(emoji: String, forPost post: BoardPost) async throws {
        let m = P7Message(withName: "wired.board.add_reaction", spec: spec)
        m.addParameter(field: "wired.board.thread", value: post.threadUUID)
        if !post.isThreadBody {
            m.addParameter(field: "wired.board.post", value: post.uuid)
        }
        m.addParameter(field: "wired.board.reaction.emoji", value: emoji)
        try await sendToBoard(m, thread(uuid: post.threadUUID).flatMap { board(path: $0.boardPath) }, holdsText: false)
        // Refresh so isOwn is accurate. Keep reactionsLoaded = true so applyReactionBroadcast
        // (which fires concurrently) can still update other clients' counts.
        try? await getReactions(forPost: post)
    }

    /// Called from `ConnectionController` when a `reaction_added` or `reaction_removed`
    /// broadcast arrives. Finds the matching post and updates its reaction summaries in-place.
    func applyReactionBroadcast(threadUUID: String, postUUID: String?,
                                emoji: String, count: Int, added: Bool, nick: String?) {
        // Locate the target post (thread body or reply).
        let target: BoardPost?
        if let postUUID {
            target = thread(uuid: threadUUID)?.posts.first { $0.uuid == postUUID }
        } else {
            target = thread(uuid: threadUUID)?.posts.first { $0.isThreadBody }
        }

        // Always keep the thread-list emoji preview in sync, regardless of whether
        // the full reaction detail has been lazily loaded for this thread.
        if postUUID == nil, let t = thread(uuid: threadUUID) {
            if count == 0 {
                t.topReactionEmojis.removeAll { $0 == emoji }
            } else if added, !t.topReactionEmojis.contains(emoji) {
                t.topReactionEmojis.append(emoji)
            }
        }

        // Unread-reaction badge: count incoming reactions from other users.
        let reactorNick = nick
        let isOwnReaction = reactorNick == nil || reactorNick == currentNick
        if added, !isOwnReaction, let t = thread(uuid: threadUUID) {
            // Only increment when the thread is not the one currently being viewed.
            if threadUUID != selectedThreadUUID {
                t.addUnreadReaction(by: reactorNick ?? "", isHidden: isHidden(nick: reactorNick ?? ""))
                connectionController.updateNotificationsBadge()
            }
        }
        if !added, !isOwnReaction, let t = thread(uuid: threadUUID) {
            t.removeUnreadReaction(by: reactorNick ?? "", isHidden: isHidden(nick: reactorNick ?? ""))
            connectionController.updateNotificationsBadge()
        }

        // If the post/reactions aren't loaded yet, store the emoji for deferred animation.
        if added, !isOwnReaction {
            if target == nil || !target!.reactionsLoaded {
                let innerKey = postUUID ?? "body"
                pendingReactionAnimations[threadUUID, default: [:]][innerKey, default: []].insert(emoji)
            }
        }

        // Post-level detail update only makes sense when reactions are already loaded.
        guard let post = target, post.reactionsLoaded else { return }

        if count == 0 {
            post.reactions.removeAll { $0.emoji == emoji }
        } else if let idx = post.reactions.firstIndex(where: { $0.emoji == emoji }) {
            // Update existing summary — preserve isOwn; append nick on addition.
            var updatedNicks = post.reactions[idx].nicks
            if added, let nick, !updatedNicks.contains(nick) {
                updatedNicks.append(nick)
            }
            // On removal we can't know which nick left without a full refresh,
            // so nicks stay slightly stale until the next getReactions call.
            post.reactions[idx] = BoardReactionSummary(
                emoji: emoji,
                count: count,
                isOwn: post.reactions[idx].isOwn,
                nicks: updatedNicks
            )
        } else if added {
            post.reactions.append(BoardReactionSummary(
                emoji: emoji, count: count, isOwn: false,
                nicks: nick.map { [$0] } ?? []
            ))
        }

        // Trigger shake animation on the chip for incoming reactions from other users.
        if added, !isOwnReaction {
            post.newReactionEmojis.insert(emoji)
            let capturedPost = post
            let capturedEmoji = emoji
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                capturedPost.newReactionEmojis.remove(capturedEmoji)
            }
        }
    }

    /// A file or a folder shared in a chat, asked with the rights of this user.
    func sharedFileInfo(path: String) async throws -> FileItem {
        let connection = try requireAsyncConnection()
        do {
            return try await FileService().getFileInfo(path: path, connection: connection)
        } catch {
            // An account may list folders without the right to get information: the listing of
            // the folder then says what the file is.
            guard String(describing: error).contains("wired.error.permission_denied") else { throw error }
            let parent = (path as NSString).deletingLastPathComponent
            for try await item in FileService().listDirectory(path: parent.isEmpty ? "/" : parent, recursive: false, connection: connection)
                where item.path == path {
                return item
            }
            throw error
        }
    }

    func requireAsyncConnection() throws -> AsyncConnection {
        guard let connection = connection as? AsyncConnection else {
            throw AsyncConnectionError.notConnected
        }

        return connection
    }

    private func normalizedRequestError(_ error: Error) -> Error {
        if let asyncError = error as? AsyncConnectionError,
           case let .serverError(message) = asyncError {
            return WiredError(message: message)
        }

        return error
    }
}
// swiftlint:enable type_body_length

// MARK: - Offline Messages

extension ConnectionRuntime {
    func openOfflineMessageConversation(with offlineUser: OfflineUser) -> MessageConversation {
        let conversation = ensureDirectConversation(
            nick: offlineUser.nick,
            userID: nil,
            login: offlineUser.login
        )
        selectedMessageConversationID = conversation.id
        selectedTab = .messages
        resetUnreads(conversation)
        persistMessages()
        return conversation
    }

    func uploadPublicKey() async {
        guard let accountID = keypairAccountID else { return }
        // Without a saved key, messages would be encrypted for a key lost at the next launch.
        guard let keyData = try? OfflineMessageKeyManager.shared
            .loadOrCreateKeyPair(forAccount: accountID, legacyUsername: currentLogin)
            .publicKey.rawRepresentation else {
            print("[Messages] offline key unavailable: offline messages stay on the server")
            return
        }
        let msg = P7Message(withName: "wired.user.set_public_key", spec: spec)
        msg.addParameter(field: "wired.user.public_key", value: keyData)
        // A second, post-quantum key, for servers that can hand it to senders. Without it
        // this device keeps receiving messages encrypted for its X25519 key alone.
        if serverSupports(field: "wired.user.kem_public_key") {
            if let kemKey = try? OfflineMessageKeyManager.shared.loadOrCreateKEMKey(forAccount: accountID) {
                msg.addParameter(field: "wired.user.kem_public_key", value: kemKey.publicKey)
            } else {
                print("[Messages] post-quantum offline key unavailable: offline messages use the X25519 key alone")
            }
        }
        _ = try? await send(msg)
    }

    /// A report is written by the server itself: it holds nothing that somebody would have encrypted. Everything else
    /// that comes in clear says so.
    func offlineText(_ text: String, isEncrypted: Bool) -> String {
        if isEncrypted { return decryptOfflineMessage(text) }
        let isReport = canSendReports && receivesReports && text.hasPrefix("Report: ") && text.contains("\nAbout: ")
        return isReport ? text : NSLocalizedString("⚠️ Not encrypted:", comment: "") + " " + text
    }

    /// Adds an offline message to its conversation. A message received twice is only added once.
    ///
    /// - Returns: Whether the message is new, whether it is saved on this Mac, and whether it is from somebody hidden.
    @discardableResult
    func receiveOfflineMessage(
        id: UUID? = nil,
        fromLogin senderLogin: String,
        senderNick: String?,
        text: String,
        date: Date,
        isEncrypted: Bool
    ) -> (isNew: Bool, isSaved: Bool, isHidden: Bool) {
        if let id, messageConversations.contains(where: { $0.messages.contains { $0.id == id } }) {
            return (false, persistMessages(), false)
        }

        let displayNick = senderNick ?? senderLogin
        let conversation = ensureDirectConversation(nick: displayNick, userID: nil, login: senderLogin)
        markIfHidden(conversation)

        conversation.messages.append(
            MessageEvent(
                id: id ?? UUID(),
                senderNick: displayNick,
                senderUserID: nil,
                senderIcon: nil,
                text: offlineText(text, isEncrypted: isEncrypted),
                date: date,
                isFromCurrentUser: false,
                attachments: []
            )
        )
        if !isBeingRead(conversation) { conversation.unreadMessagesCount += 1 }
        sortMessageConversations()
        connectionController.updateNotificationsBadge()
        return (true, persistMessages(), conversation.isHidden)
    }

    private func decryptOfflineMessage(_ text: String) -> String {
        // Try the host-scoped key first, then fall back to the legacy login-only
        // slot for any keypair created before account-scoping was introduced.
        let keys = [keypairAccountID, currentLogin]
            .compactMap { $0 }
            .compactMap { try? OfflineMessageKeyManager.shared.privateKey(forAccount: $0) }
        // Only needed for a message encrypted for both keys of this device.
        let kemKey = OfflineMessageCrypto.isHybrid(blob: text)
            ? keypairAccountID.flatMap { try? OfflineMessageKeyManager.shared.kemKey(forAccount: $0) }
            : nil
        return keys.lazy.compactMap { try? OfflineMessageCrypto.decrypt(blob: text, privateKey: $0, kemKey: kemKey) }.first
            ?? NSLocalizedString("[Encrypted message — decryption key not available]", comment: "")
    }

    /// Tells the server that a message is saved on this Mac, so that it deletes its copy.
    func confirmOfflineMessage(_ id: String) async {
        guard serverSupports("wired.message.offline_received") else { return }
        let message = P7Message(withName: "wired.message.offline_received", spec: spec)
        message.addParameter(field: "wired.message.offline.id", value: id)
        // On failure the server sends the message again at the next login: it is then ignored.
        _ = try? await send(message)
    }

    private func serverSupports(field fieldName: String) -> Bool {
        guard spec.fieldsByName[fieldName] != nil, let socket = connection?.socket else { return false }
        return socket.peerKnows(fieldNamed: fieldName)
    }

    func serverSupports(_ messageName: String) -> Bool {
        guard spec.messagesByName[messageName] != nil, let socket = connection?.socket else { return false }
        return socket.peerKnows(messageNamed: messageName)
    }

    /// Encrypts `text` for each device of `login` and leaves it on the server.
    fileprivate func sendOfflineMessage(_ text: String, toLogin login: String, nick: String?) async throws {
        func failure(_ message: String) -> WiredError {
            WiredError(withTitle: NSLocalizedString("Offline Message", comment: ""), message: message)
        }

        // Some servers hold a key for this shared account, and would take a message nobody can read.
        guard MessageConversation.identifyingLogin(login) != nil else {
            throw failure(NSLocalizedString("This person has left: no message can be left for them.", comment: ""))
        }

        let supportsCopies = serverSupports("wired.message.send_offline_copies")
        // An older server would show the encrypted text to a connected recipient.
        let seemsConnected = peopleHere.contains { $0.nick == nick && $0.id != userID }
        if !supportsCopies, seemsConnected {
            throw failure(NSLocalizedString("This person seems to be connected. Open a private message from the user list.", comment: ""))
        }

        let keyRequest = P7Message(withName: "wired.user.get_public_key", spec: spec)
        keyRequest.addParameter(field: "wired.message.offline.recipient_login", value: login)
        let response = try await send(keyRequest)

        var keys: [OfflineMessageCrypto.Device] = []
        if supportsCopies {
            let encoded = response?.stringList(forField: "wired.user.public_keys") ?? []
            // Post-quantum keys come in the same order; an empty one is a device without.
            let kemEncoded = response?.stringList(forField: "wired.user.kem_public_keys") ?? []
            keys = encoded.enumerated().compactMap { index, value in
                guard let key = Data(base64Encoded: value) else { return nil }
                let kemKey = kemEncoded.count == encoded.count ? Data(base64Encoded: kemEncoded[index]) : nil
                return OfflineMessageCrypto.Device(key: key, kemKey: kemKey.flatMap { $0.isEmpty ? nil : $0 })
            }
        } else if let key = response?.data(forField: "wired.user.public_key"), !key.isEmpty {
            keys = [OfflineMessageCrypto.Device(key: key, kemKey: nil)]
        }
        guard !keys.isEmpty else {
            throw failure(NSLocalizedString(
                "This user hasn't enabled offline messaging yet. They need to connect at least once with a compatible client to register their encryption key.",
                comment: ""
            ))
        }

        let copies: [OfflineMessageCrypto.Copy]
        do {
            copies = try OfflineMessageCrypto.copies(of: text, for: keys)
        } catch OfflineMessageCrypto.CryptoError.messageTooLong {
            throw failure(NSLocalizedString("This message is too long to be sent offline.", comment: ""))
        } catch {
            throw failure(NSLocalizedString("Failed to encrypt message.", comment: ""))
        }

        let message: P7Message
        if supportsCopies {
            message = P7Message(withName: "wired.message.send_offline_copies", spec: spec)
            message.addParameter(field: "wired.message.offline.recipient_keys", value: copies.map { $0.key.base64EncodedString() })
            message.addParameter(field: "wired.message.offline.bodies", value: copies.map(\.body))
        } else {
            message = P7Message(withName: "wired.message.send_offline_message", spec: spec)
            message.addParameter(field: "wired.message.message", value: copies[0].body)
            message.addParameter(field: "wired.message.offline.encrypted", value: true)
        }
        message.addParameter(field: "wired.message.offline.recipient_login", value: login)

        if let response = try await send(message), response.name == "wired.error" {
            throw WiredError(message: response)
        }
    }
}
