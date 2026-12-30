//
//  Reporting.swift
//  Wired 3
//
//  Reports of a person, or of what they wrote, to those who look after a server.
//

import Foundation
import WiredSwift

/// Who a menu speaks of, and what they wrote when there is something.
struct ReportSubject: Identifiable, Equatable {
    let id = UUID()
    let nick: String
    /// The linked server they are of, by name.
    var origin: String?
    /// Kept with the nickname when they are hidden. The server finds it by itself for a report.
    var login: String?
    /// Only while they are connected.
    var userID: UInt32?
    var chatID: UInt32?
    var threadUUID: String?
    var postUUID: String?
    var quote = ""

    /// « Paul · The Workshop » for somebody of a linked server.
    var name: String { LinkedAuthor.name(nick, from: origin) }

    /// The server takes 2000 characters of it.
    static let longestQuote = 2000
    static let longestComment = 1000
}

enum ReportReason: UInt32, CaseIterable, Identifiable {
    // The values of `wired.report.reason`, in the order they are proposed.
    case spam = 1, harassment = 2, hateOrViolence = 3, sexualContent = 4, illegalContent = 5, other = 0

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .spam: String(localized: "Spam")
        case .harassment: String(localized: "Harassment")
        case .hateOrViolence: String(localized: "Hate or Violence")
        case .sexualContent: String(localized: "Sexual Content")
        case .illegalContent: String(localized: "Illegal Content")
        case .other: String(localized: "Other")
        }
    }
}

enum ReportError: Error, Equatable {
    /// This server does not know reports, or nobody there can receive one.
    case notReceived
    /// Nobody but the one who reports.
    case onlyReceiver
    case tooMany
    case other(String)
}

extension ReportSubject {
    /// A picture or a file is not sent: its name says it was there.
    static func quote(_ text: String, attachments: [ChatAttachmentDescriptor]) -> String {
        let text = text.replacingAttachmentReferences.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = attachments.map { $0.isImage ? "[picture: \($0.name)]" : "[file: \($0.name)]" }.filter { !text.contains($0) }
        return String(([text].filter { !$0.isEmpty } + names).joined(separator: "\n").prefix(longestQuote))
    }
}

private extension String {
    /// A post holds its pictures as links nobody can read outside of it.
    var replacingAttachmentReferences: String {
        guard contains("(attachment://") else { return self }
        var result = self
        for (pattern, template) in [(#"!\[([^\]]*)\]\(attachment://[^)]*\)"#, "[picture: $1]"), (#"\[([^\]]*)\]\(attachment://[^)]*\)"#, "[file: $1]")] {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result
    }
}

// MARK: - What can be reported. Nil for what is the user's own.

extension ConnectionRuntime {
    private func isConnected(_ user: User) -> Bool {
        // The number may be that of somebody else since, in a message that is old.
        (chats + private_chats).contains { $0.users.contains { $0 === user || ($0.id == user.id && $0.nick == user.nick) } }
    }

    func reportSubject(for user: User) -> ReportSubject? {
        guard user.id != userID else { return nil }
        if let origin = user.origin {
            // Their number is that of this chat only.
            let chat = chats.first { $0.users.contains { $0 === user } }
            return ReportSubject(nick: user.nick, origin: origin, userID: chat == nil ? nil : user.id, chatID: chat?.id)
        }
        return ReportSubject(nick: user.nick, login: user.login.isEmpty ? nil : user.login, userID: isConnected(user) ? user.id : nil)
    }

    func reportSubject(for user: OfflineUser) -> ReportSubject? {
        guard user.login.caseInsensitiveCompare(currentLogin ?? "") != .orderedSame else { return nil }
        return ReportSubject(nick: user.nick, login: user.login)
    }

    func reportSubject(for event: ChatEvent) -> ReportSubject? {
        guard event.type == .say || event.type == .me, event.isFromCurrentUser != true else { return nil }
        let quote = ReportSubject.quote(event.text, attachments: event.attachments)
        // From the history, the number is that of another session.
        guard event.isFromCurrentUser == nil else {
            return ReportSubject(nick: event.user.nick, origin: event.user.origin, chatID: event.chat.id, quote: quote)
        }
        guard var subject = reportSubject(for: event.user) else { return nil }
        subject.chatID = event.chat.id
        subject.quote = quote
        return subject
    }

    /// A private message, or without one the person a conversation is with.
    func reportSubject(for message: MessageEvent? = nil, in conversation: MessageConversation) -> ReportSubject? {
        guard message?.isFromCurrentUser != true else { return nil }
        let quote = message.map { ReportSubject.quote($0.text, attachments: $0.attachments) } ?? ""
        guard conversation.kind == .direct else {
            guard let message, let sender = message.senderUserID, sender != userID, !message.senderNick.hasPrefix("User #") else { return nil }
            let user = peopleHere.first { $0.id == sender && $0.nick == message.senderNick }
            return ReportSubject(nick: message.senderNick, userID: user?.id, quote: quote)
        }
        guard let nick = message?.senderNick ?? conversation.participantNick else { return nil }
        return ReportSubject(nick: nick, login: conversation.participantLogin, userID: onlineUser(for: conversation)?.id, quote: quote)
    }

    func reportSubject(for thread: BoardThread) -> ReportSubject? {
        guard !thread.isOwn else { return nil }
        let text = thread.body.map { ReportSubject.quote($0.text, attachments: $0.attachments) } ?? ""
        return ReportSubject(nick: thread.nick, origin: thread.authorServer, threadUUID: thread.uuid,
                             quote: [thread.subject, text].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    func reportSubject(for post: BoardPost) -> ReportSubject? {
        guard !post.isOwn else { return nil }
        if post.isThreadBody, let thread = thread(uuid: post.threadUUID) { return reportSubject(for: thread) }
        return ReportSubject(nick: post.nick, origin: post.authorServer, threadUUID: post.threadUUID, postUUID: post.isThreadBody ? nil : post.uuid,
                             quote: ReportSubject.quote(post.text, attachments: post.attachments))
    }

    // MARK: Sending

    var canSendReports: Bool { serverSupports("wired.report.send") }
    var receivesReports: Bool { hasPrivilege("wired.account.user.ban_users") }

    func reportMessage(about subject: ReportSubject, reason: ReportReason, comment: String) -> P7Message {
        let message = P7Message(withName: "wired.report.send", spec: spec)
        message.addParameter(field: "wired.report.reason", value: reason.rawValue)
        message.addParameter(field: "wired.user.nick", value: subject.nick)
        if let threadUUID = subject.threadUUID {
            // The server reads the text and its author itself.
            message.addParameter(field: "wired.board.thread", value: threadUUID)
            if let postUUID = subject.postUUID { message.addParameter(field: "wired.board.post", value: postUUID) }
            if let origin = subject.origin {
                message.addParameter(field: "wired.federation.author", value: origin)
                // For when that server is away.
                addQuote(of: subject, to: message)
            }
        } else {
            if let userID = subject.userID { message.addParameter(field: "wired.user.id", value: userID) }
            if let origin = subject.origin { message.addParameter(field: "wired.federation.author", value: origin) }
            if let chatID = subject.chatID { message.addParameter(field: "wired.chat.id", value: chatID) }
            addQuote(of: subject, to: message)
        }
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !comment.isEmpty { message.addParameter(field: "wired.report.comment", value: String(comment.prefix(ReportSubject.longestComment))) }
        return message
    }

    private func addQuote(of subject: ReportSubject, to message: P7Message) {
        guard !subject.quote.isEmpty else { return }
        message.addParameter(field: "wired.report.quote", value: String(subject.quote.prefix(ReportSubject.longestQuote)))
    }

    func sendReport(about subject: ReportSubject, reason: ReportReason, comment: String) async throws(ReportError) {
        guard canSendReports else { throw .notReceived }
        do {
            let response = try await connectionController.socketClient.send(reportMessage(about: subject, reason: reason, comment: comment), on: id)
            if let response, response.name == "wired.error" { throw AsyncConnectionError.serverError(response) }
        } catch {
            let error = Self.reportError(from: error)
            throw error == .notReceived && receivesReports ? .onlyReceiver : error
        }
    }

    static func reportError(from error: Error) -> ReportError {
        guard case AsyncConnectionError.serverError(let message) = error else {
            return .other(String(localized: "The report was not sent: the connection is lost."))
        }
        switch message.enumeration(forField: "wired.error").flatMap({ spec.errorsByID[Int($0)]?.name }) {
        case "wired.error.user_not_found", "wired.error.unrecognized_message": return .notReceived
        case "wired.error.permission_denied": return .tooMany
        case "wired.error.thread_not_found", "wired.error.post_not_found": return .other(String(localized: "This text is no longer on the server."))
        default: return .other(message.string(forField: "wired.error.string") ?? String(localized: "The report was not sent."))
        }
    }

    /// For whoever looks after the server, by another way.
    static func copiedText(about subject: ReportSubject, reason: ReportReason?, comment: String) -> String {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = subject.quote.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "> \($0)" }.joined(separator: "\n")
        return [subject.name + (reason.map { " — \($0.title)" } ?? ""),
                subject.quote.isEmpty ? "" : quote, comment].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
