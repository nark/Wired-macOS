//
//  SharedItems.swift
//  Wired-macOS
//
//  A thread, a post, a file or a folder talked about in a chat or a private message.
//  The message carries its title and a link (WiredLink); each reader's client asks the server
//  for the rest, with the reader's own rights.
//

import Foundation
import SwiftUI
import WiredSwift
#if os(macOS)
import AppKit
#endif

struct SharedItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case thread, post, file, folder
    }

    let id = UUID()
    let kind: Kind
    let title: String
    /// Without its server: said on the server it comes from.
    let link: WiredLink
    /// Who wrote it, for a thread or a post: invited first to a new private chat.
    var author: String?
    /// The chat it was dropped on: chosen to begin with.
    var preferredChatID: UInt32?

    @MainActor
    static func thread(_ thread: BoardThread) -> SharedItem {
        SharedItem(
            kind: .thread,
            title: thread.subject,
            link: WiredLink(.thread(board: thread.boardPath, thread: thread.uuid, post: nil)),
            // Somebody of another server cannot be invited to a chat of this one.
            author: thread.authorServer == nil ? thread.nick : nil
        )
    }

    @MainActor
    static func post(_ post: BoardPost, in thread: BoardThread) -> SharedItem {
        if post.isThreadBody { return .thread(thread) }
        return SharedItem(
            kind: .post,
            title: thread.subject,
            link: WiredLink(.thread(board: thread.boardPath, thread: thread.uuid, post: post.uuid)),
            author: post.authorServer == nil ? post.nick : nil
        )
    }

    @MainActor
    static func file(_ file: FileItem) -> SharedItem {
        SharedItem(
            kind: file.type.isDirectoryLike ? .folder : .file,
            title: file.name,
            link: WiredLink(.file(path: file.path))
        )
    }

    /// The name of the action: "Chat", « Discuter ». "Chat" alone already names the section.
    static var chatActionTitle: String { String(localized: "action.chat", defaultValue: "Chat") }

    /// The line said in the chat: its title, a dash, the link.
    var line: String { WiredLink.line(title: title, link: link) }
}

/// Where the Chat window sends what is talked about.
enum ChatAboutDestination: Hashable {
    case publicChat(UInt32)
    case privateChat(UInt32)
    case newPrivateChat([UInt32])
    case privateMessage(UInt32)
}

extension ConnectionRuntime {
    /// "host" or "host:port", as a link said outside Wired names this server.
    var sharedLinkServer: String? {
        guard let url = connection?.url, !url.hostname.isEmpty else { return nil }
        return url.port == Wired.wiredPort ? url.hostname : "\(url.hostname):\(url.port)"
    }

    /// The link with this server in it, to be pasted outside Wired.
    func copyLink(of item: SharedItem) {
        let link = WiredLink(item.link.target, server: sharedLinkServer)
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.string, forType: .string)
        #else
        UIPasteboard.general.string = link.string
        #endif
    }

    /// The people of the public chat, but the user.
    var otherOnlineUsers: [User] {
        (chat(withID: 1)?.users ?? [])
            .filter { $0.id != userID && $0.origin == nil && !isHidden($0) }
            .sorted { $0.nick.localizedCaseInsensitiveCompare($1.nick) == .orderedAscending }
    }

    /// Says the item, after what the user wrote, where they chose; then shows it there.
    @MainActor
    func send(_ item: SharedItem, comment: String, to destination: ChatAboutDestination) async throws {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = comment.isEmpty ? item.line : comment + "\n" + item.line

        switch destination {
        case .publicChat(let chatID):
            _ = try await sendChatMessage(chatID, text)
            selectedChatID = chatID
            selectedTab = .chats
        case .privateChat(let chatID):
            _ = try await sendChatMessage(chatID, text)
            selectedChatID = chatID
            selectedTab = .chats
        case .newPrivateChat(let userIDs):
            // The server gives a message only to those in the chat at that moment: it waits in the
            // field of the new chat until the invited have come or said no, then goes by itself.
            let chatID = try await createPrivateChat()
            chatDrafts[chatID] = text
            for userID in userIDs {
                try await inviteUserToPrivateChat(userID: userID, chatID: chatID)
            }
            selectedChatID = chatID
            selectedTab = .chats
            Task { @MainActor in await sendWhenInvitedHaveAnswered(text, in: chatID, invited: Set(userIDs)) }
        case .privateMessage(let userID):
            guard let user = otherOnlineUsers.first(where: { $0.id == userID }) else {
                throw WiredError(withTitle: "Private Message", message: "This user is no longer connected.")
            }
            let conversation = openPrivateMessageConversation(with: user)
            try await sendPrivateMessage(text, in: conversation)
        }
    }

    /// Shows what a link points to on this server: the post in the boards, the file in Files.
    @MainActor
    func show(_ link: WiredLink) {
        switch link.target {
        case let .thread(board, thread, post):
            // Where it is now: its board may have been renamed since.
            guard let boardPath = self.thread(uuid: thread)?.boardPath ?? board else { return }
            requestedBoardPost = BoardPostRequest(boardPath: boardPath, threadUUID: thread, postUUID: post)
            selectedTab = .boards
        case let .file(path):
            selectedTab = .files
            let request = RemoteTransferPathRequest(connectionID: id, path: path)
            // Leave the window the time to show the files of this server: only they listen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NotificationCenter.default.post(name: .revealRemoteTransferPath, object: request)
            }
        }
    }
}

extension ConnectionRuntime {
    /// Sends what waits in a new private chat once every invited person has joined or declined,
    /// or after a while to those who have come. Nobody came: it stays in the field.
    @MainActor
    func sendWhenInvitedHaveAnswered(_ text: String, in chatID: UInt32, invited: Set<UInt32>,
                                     patience: Duration = .seconds(90)) async {
        let clock = ContinuousClock()
        let deadline = clock.now + patience
        func present() -> Set<UInt32> { Set(chat(withID: chatID)?.users.map(\.id) ?? []).intersection(invited) }
        while clock.now < deadline {
            let answered = present().union(declinedChatInvitations[chatID] ?? [])
            if answered.isSuperset(of: invited) { break }
            try? await Task.sleep(for: .milliseconds(300))
        }
        // Sent by hand meanwhile, changed, or nobody to read it: left to the user.
        guard chatDrafts[chatID] == text, !present().isEmpty else { return }
        do {
            _ = try await sendChatMessage(chatID, text)
            chatDrafts[chatID] = nil
        } catch {
            lastError = error
        }
    }
}

extension String {
    /// The message cut into its words and what it shares, when it shares something on this server;
    /// nil when it shares nothing.
    var sharedPieces: [WiredLink.Piece]? {
        guard contains("wired") || contains("WIRED") || contains("Wired") else { return nil }
        let pieces = WiredLink.pieces(of: self).map { piece -> WiredLink.Piece in
            // A link to another server stays as it was said.
            if case let .shared(title, link) = piece, link.server != nil {
                return .text(WiredLink.line(title: title, link: link))
            }
            return piece
        }
        return pieces.contains { if case .shared = $0 { return true } else { return false } } ? pieces : nil
    }

    /// The message as a list or a notification shows it: what it shares by its title, not its address.
    var withSharedItemsByTitle: String {
        guard let pieces = sharedPieces else { return self }
        return pieces.map { piece in
            switch piece {
            case .text(let text): return text
            case let .shared(title, link):
                if let title, !title.isEmpty { return title }
                if case .file(let path) = link.target { return (path as NSString).lastPathComponent }
                return String(localized: "Thread")
            }
        }.joined(separator: " ")
    }

    /// The start of a post, in plain words, for a card.
    func sharedExcerpt(limit: Int = 180) -> String {
        var text = replacingOccurrences(of: #"\[([^\]]+)\]\(attachment://[^)]*\)"#, with: "$1", options: .regularExpression)
        text = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(">") }
            .joined(separator: " ")
        for mark in ["**", "__", "~~", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        guard text.count > limit else { return text }
        return String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
