//
//  Mentioning.swift
//  Wired 3
//
//  What names the user, in the chats and on the boards. The rule itself is `Mentions`, in WiredSwift.
//

import SwiftUI
import UserNotifications
import WiredSwift
#if os(macOS)
import AppKit
#endif

extension Color {
    /// The mark of a mention: neither the blue of what is unread nor the red of the rail. White reads on it.
    static let mention = Color(red: 0.76, green: 0.33, blue: 0)
#if os(macOS)
    /// The same, written on the ground of the window.
    static let mentionText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(red: 1, green: 0.62, blue: 0.3, alpha: 1) : NSColor(red: 0.70, green: 0.29, blue: 0, alpha: 1)
    })
#endif
}

extension ConnectionRuntime {
    /// The nickname of the user when `text`, written by `sender`, names them.
    func nickNamed(in text: String, by sender: String, among people: [User]) -> String? {
        guard let nick = currentNick, !nick.isEmpty,
              // The same person from another device.
              sender.compare(nick, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame,
              Mentions.contains(nick, in: text) else { return nil }
        // Only now is it worth asking whether it belongs to a longer nickname, "Jean Paul" for "Jean".
        return Mentions.contains(nick, in: text, others: people.map(\.nick)) ? nick : nil
    }

    /// Those whose nickname can complete what is typed in a chat, in the order they came.
    func nicksToComplete(in chat: Chat) -> [String] {
        chat.users.filter { $0.id != userID }.map(\.nick)
    }

    /// On the boards: those who write in the thread, the last first, then those who are connected.
    func nicksToCompleteOnBoards() -> [String] {
        let nick = currentNick
        let writers = selectedThreadUUID.flatMap { thread(uuid: $0) }.map { $0.posts.reversed().filter { !$0.isOwn }.map(\.nick) } ?? []
        let present = chat(withID: 1).map { nicksToComplete(in: $0) } ?? []
        var seen = Set<String>()
        return (writers + present).filter { $0 != nick && !$0.isEmpty && seen.insert($0).inserted }
    }

    var totalUnreadChatMentions: Int { (chats + private_chats).reduce(0) { $0 + $1.unreadMentionsCount } }
    var totalUnreadBoardMentions: Int { boards.reduce(0) { $0 + $1.unreadMentionsCount } }
    var totalUnreadMentions: Int { totalUnreadChatMentions + totalUnreadBoardMentions }
}

extension String {
    /// Without what is quoted from others: the reply to a post that names somebody does not name them again.
    var withoutQuotedLines: String {
        guard contains(">") else { return self }
        return components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }.joined(separator: "\n")
    }
}

extension AttributedString {
    /// Sets off the nickname of the user where the text names them.
    func markingMentions(of nick: String?, inOwnColors: Bool = false) -> AttributedString {
        guard let nick else { return self }
        let text = String(characters)
        let ranges = Mentions.ranges(of: nick, in: text)
        guard !ranges.isEmpty else { return self }
        var result = self
        for range in ranges {
            guard let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            // On a bubble the user has given a colour, that colour stays.
            if !inOwnColors { result[lower..<upper].backgroundColor = Color.mention.opacity(0.24) }
        }
        return result
    }
}

/// How many unread messages name the user.
struct MentionBadge: View {
    let count: Int
    /// Beside a count of what is unread, in a narrow row.
    var isMarkOnly = false

    var body: some View {
        if count > 0 {
            Text(verbatim: isMarkOnly ? "@" : count > 99 ? "@ 99+" : "@ \(count)")
                .unreadBadge(Capsule().fill(Color.mention))
                .accessibilityLabel(Text("\(count) mentions"))
                .help("Messages that mention you")
        }
    }
}

extension View {
    /// A message that names the user stands out from the others, and is known to have been seen once on screen.
    func mentionMark(of message: ChatEvent) -> some View { modifier(MentionMark(message: message)) }
}

private struct MentionMark: ViewModifier {
    let message: ChatEvent

    func body(content: Content) -> some View {
        if message.mentionedNick == nil {
            content
        } else {
            content
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.mention.opacity(0.10))
                        .overlay(alignment: .leading) { Capsule().fill(Color.mention).frame(width: 3).padding(.vertical, 4) }
                        .padding(.horizontal, -6)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Mentions you")
                .onGeometryChange(for: Bool.self) { geometry in
                    geometry.bounds(of: .scrollView(axis: .vertical))?.intersects(CGRect(origin: .zero, size: geometry.size)) ?? false
                } action: { isOnScreen in
                    if isOnScreen { message.chat.hasSeenMention(message.id) }
                }
        }
    }
}

#if os(macOS)
/// Goes from one message that names the user to the next, while some have not been seen.
struct NextMentionButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        if count > 0 {
            Button(action: action) {
                HStack(spacing: 5) {
                    Text(verbatim: "@ \(count)").font(.callout.weight(.semibold)).monospacedDigit()
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .semibold))
                }
                    .foregroundStyle(Color.mentionText)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .floatingSurface(in: Capsule())
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .help("Go to the next mention (⇧⌘M)")
            .accessibilityLabel("Go to the next mention")
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }
}
#endif

// MARK: - Notifications

/// Where a notification leads.
struct NotificationTarget: Equatable {
    let connectionID: UUID
    var chatID: UInt32?
    var messageID: UUID?
    var boardPath: String?
    var threadUUID: String?
    var postUUID: String?

    init(connectionID: UUID, chatID: UInt32? = nil, messageID: UUID? = nil, boardPath: String? = nil, threadUUID: String? = nil, postUUID: String? = nil) {
        self.connectionID = connectionID
        self.chatID = chatID
        self.messageID = messageID
        self.boardPath = boardPath
        self.threadUUID = threadUUID
        self.postUUID = postUUID
    }

    init?(_ userInfo: [AnyHashable: Any]) {
        guard let connection = (userInfo["connection"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        connectionID = connection
        chatID = (userInfo["chat"] as? NSNumber)?.uint32Value
        messageID = (userInfo["message"] as? String).flatMap(UUID.init(uuidString:))
        boardPath = userInfo["board"] as? String
        threadUUID = userInfo["thread"] as? String
        postUUID = userInfo["post"] as? String
    }

    var userInfo: [String: Any] {
        var info: [String: Any] = ["connection": connectionID.uuidString]
        if let chatID { info["chat"] = NSNumber(value: chatID) }
        if let messageID { info["message"] = messageID.uuidString }
        if let boardPath { info["board"] = boardPath }
        if let threadUUID { info["thread"] = threadUUID }
        if let postUUID { info["post"] = postUUID }
        return info
    }
}

/// A post to be shown by the boards of a connection.
struct BoardPostRequest: Equatable {
    let id = UUID()
    let boardPath: String
    let threadUUID: String
    let postUUID: String?
}

#if os(macOS)
/// Receives the clicks on the notifications. A click may open the application: it is kept until there is something
/// to show it in.
@MainActor
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    /// Shown as a banner even when Wired is in front: the chat it speaks of is not the one on screen.
    nonisolated static let showsInFrontKey = "showsInFront"

    private var waiting: NotificationTarget?
    weak var controller: ConnectionController? {
        didSet {
            guard let controller, let target = waiting else { return }
            waiting = nil
            controller.open(target)
        }
    }

    func start() { UNUserNotificationCenter.current().delegate = self }

    func open(_ target: NotificationTarget) {
        if let controller { controller.open(target) } else { waiting = target }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // The others stay as they were without this object: nothing over the window being used.
        notification.request.content.userInfo[Self.showsInFrontKey] as? Bool == true ? [.banner, .list, .sound] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let target = NotificationTarget(response.notification.request.content.userInfo) else { return }
        await MainActor.run { NotificationRouter.shared.open(target) }
    }
}
#endif

extension ConnectionController {
    /// Shows what a notification speaks of. Connects first to a favourite that is not connected.
    @MainActor
    func open(_ target: NotificationTarget) {
        if let runtime = runtime(for: target.connectionID), runtime.status == .connected {
            show(target, in: runtime)
            return
        }
        connectBookmark(withID: target.connectionID)
        guard runtime(for: target.connectionID) != nil else { return bringAMainWindowForward() }
        requestSelection(of: target.connectionID)
        Task { @MainActor [weak self] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let runtime = self.runtime(for: target.connectionID) else { return }
                if runtime.status == .connected, runtime.joined { return self.show(target, in: runtime) }
            }
        }
    }

    @MainActor
    private func show(_ target: NotificationTarget, in runtime: ConnectionRuntime) {
        if let boardPath = target.boardPath, let threadUUID = target.threadUUID {
            runtime.requestedBoardPost = BoardPostRequest(boardPath: boardPath, threadUUID: threadUUID, postUUID: target.postUUID)
            runtime.selectedTab = .boards
        } else if let chat = target.chatID.flatMap({ runtime.chat(withID: $0) }) {
            // The message itself is only known until Wired quits.
            chat.messageToShow = target.messageID.flatMap { id in chat.messages.last { $0.id == id }?.id }
            runtime.selectedChatID = chat.id
            requestedChat = (runtime.id, chat.id)
            runtime.selectedTab = .chats
        }
        requestSelection(of: target.connectionID)
    }

    @MainActor
    private func requestSelection(of connectionID: UUID) {
        requestedSelectionOpensWindow = false
        // The same server may be asked for twice in a row.
        requestedSelectionID = nil
        requestedSelectionID = connectionID
        bringAMainWindowForward()
    }

    @MainActor
    private func bringAMainWindowForward() {
#if os(macOS)
        NSApp.activate(ignoringOtherApps: true)
        if frontMainWindowNumber() != nil {
            bringFrontMainWindowForward()
        } else {
            // As a click on the icon in the Dock does: with no window open, the system asks for one.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
#endif
    }
}
