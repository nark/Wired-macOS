//
//  QuickSearchActions.swift
//  Wired 3
//
//  What Return and ⌘Return do with a result: show it in the main window, on the right server,
//  in the right section, selected.
//

import AppKit
import Foundation
import WiredSwift

@MainActor
struct QuickSearchActions {
    let controller: ConnectionController
    var transfers: TransferManager?
    var openWindow: (String) -> Void = { _ in }

    // MARK: - Names

    /// The name of Return, for the preview and the footer.
    static func primaryTitle(of target: QuickSearchResult.Target) -> String {
        switch target {
        case .server(_, let isConnected, _, _):
            return isConnected ? String(localized: "quicksearch.action.show", defaultValue: "Show")
                : String(localized: "Connect")
        case .person: return String(localized: "Private Message")
        case .chat, .chatLine: return String(localized: "quicksearch.action.show_in_chat", defaultValue: "Show in the Chat")
        case .conversation: return String(localized: "quicksearch.action.show_message", defaultValue: "Show the Message")
        case .boardPost(_, _, _, let post, _, _):
            return post == nil ? String(localized: "Open Thread") : String(localized: "Open Post")
        case .file: return String(localized: "Show in Files")
        }
    }

    /// The name of ⌘Return; nil when there is none.
    static func secondaryTitle(of target: QuickSearchResult.Target) -> String? {
        switch target {
        case .person: return String(localized: "quicksearch.action.private_chat", defaultValue: "Private Chat")
        case .chatLine(let line): return line.storedID == nil ? nil : String(localized: "Chat History")
        case .boardPost: return String(localized: "Chat…")
        case .file(_, let item): return item.type.isDirectoryLike ? nil : String(localized: "quicksearch.action.download", defaultValue: "Download")
        default: return nil
        }
    }

    // MARK: - Return

    func open(_ result: QuickSearchResult) {
        switch result.target {
        case .server(let id, _, _, _):
            controller.open(NotificationTarget(connectionID: id))
        case .person(let connectionID, let userID, _, _, _, _, _):
            guard let runtime = connectedRuntime(connectionID),
                  let user = runtime.otherOnlineUsers.first(where: { $0.id == userID }) else { return }
            _ = runtime.openPrivateMessageConversation(with: user)
            controller.open(NotificationTarget(connectionID: connectionID))
        case .chat(let connectionID, let chatID, _, _, _):
            controller.open(NotificationTarget(connectionID: connectionID, chatID: chatID))
        case .chatLine(let line):
            openLine(line)
        case .conversation(let connectionID, let conversationID, let messageID, _, _):
            if let runtime = connectedRuntime(connectionID) {
                showConversation(conversationID, message: messageID, in: runtime)
                controller.open(NotificationTarget(connectionID: connectionID))
            } else {
                // A favorite not connected: connected first, as a notification does; its kept
                // conversations come back with it.
                controller.open(NotificationTarget(connectionID: connectionID))
                Task { @MainActor [controller] in
                    for _ in 0..<100 {
                        try? await Task.sleep(for: .milliseconds(200))
                        guard let runtime = controller.runtime(for: connectionID) else { continue }
                        if runtime.status == .connected, runtime.joined {
                            return showConversation(conversationID, message: messageID, in: runtime)
                        }
                    }
                }
            }
        case .boardPost(let connectionID, let boardPath, let threadUUID, let postUUID, _, _):
            controller.open(NotificationTarget(connectionID: connectionID, boardPath: boardPath, threadUUID: threadUUID, postUUID: postUUID))
        case .file(let connectionID, let item):
            guard let runtime = connectedRuntime(connectionID) else { return }
            runtime.show(WiredLink(.file(path: item.path)))
            controller.open(NotificationTarget(connectionID: connectionID))
        }
    }

    private func showConversation(_ id: UUID, message: UUID?, in runtime: ConnectionRuntime) {
        guard let conversation = runtime.messageConversations.first(where: { $0.id == id }) else { return }
        runtime.selectedMessageConversationID = conversation.id
        runtime.selectedTab = .messages
        conversation.messageToShow = message
    }

    private func openLine(_ line: QuickSearchResult.ChatLine) {
        // On screen: in its chat. Only in the history: in the Chat History window.
        if let connectionID = line.connectionID, let runtime = connectedRuntime(connectionID),
           let chat = runtime.chat(withID: line.chatID) {
            let liveID = line.liveMessageID ?? chat.messages.last { event in
                event.text.withSharedItemsByTitle == line.text && abs(event.date.timeIntervalSince(line.date)) < 2
            }?.id
            if let liveID {
                controller.open(NotificationTarget(connectionID: connectionID, chatID: chat.id, messageID: liveID))
                return
            }
        }
        showInHistory(line)
    }

    private func showInHistory(_ line: QuickSearchResult.ChatLine) {
        guard let key = line.historyKey, let storedID = line.storedID, let dayKey = line.dayKey else { return }
        ChatHistoryNavigation.shared.request = ChatHistoryNavigation.Request(connectionKey: key, dayKey: dayKey, eventID: storedID)
        NSApp.activate(ignoringOtherApps: true)
        openWindow("chat-history")
    }

    // MARK: - ⌘Return

    func openSecondary(_ result: QuickSearchResult) {
        switch result.target {
        case .person(let connectionID, let userID, _, _, _, _, _):
            guard let runtime = connectedRuntime(connectionID) else { return }
            runtime.selectedTab = .chats
            Task { @MainActor in
                do { try await runtime.createPrivateChat(inviting: userID) } catch { runtime.lastError = error }
            }
            controller.open(NotificationTarget(connectionID: connectionID))
        case .chatLine(let line):
            showInHistory(line)
        case .boardPost(let connectionID, let boardPath, let threadUUID, let postUUID, let nick, _):
            guard let runtime = connectedRuntime(connectionID) else { return }
            let item = SharedItem(kind: postUUID == nil ? .thread : .post, title: result.title,
                                  link: WiredLink(.thread(board: boardPath, thread: threadUUID, post: postUUID)), author: nick)
            controller.open(NotificationTarget(connectionID: connectionID, boardPath: boardPath, threadUUID: threadUUID, postUUID: postUUID))
            runtime.chatAboutItem = item
        case .file(let connectionID, let item):
            guard !item.type.isDirectoryLike, connectedRuntime(connectionID) != nil else { return }
            transfers?.download(item, with: connectionID)
        default:
            open(result)
        }
    }

    private func connectedRuntime(_ id: UUID) -> ConnectionRuntime? {
        guard let runtime = controller.runtime(for: id), runtime.status == .connected else { return nil }
        return runtime
    }
}

/// A line of the history to show, asked for by Search Everywhere.
@MainActor
@Observable
final class ChatHistoryNavigation {
    struct Request: Equatable {
        let connectionKey: String
        let dayKey: String
        let eventID: UUID
        let serial = UUID()
    }

    static let shared = ChatHistoryNavigation()
    var request: Request?
}
