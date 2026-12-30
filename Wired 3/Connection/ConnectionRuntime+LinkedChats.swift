//
//  ConnectionRuntime+LinkedChats.swift
//  Wired 3
//
//  The public chats shared between linked servers, and the people of these servers in them.
//

import Foundation
import WiredSwift

extension ConnectionRuntime {
    /// Those connected to this server. Somebody of a linked one has another number in each chat, and is only
    /// there: no private message, no invitation.
    var peopleHere: [User] { (chats + private_chats).flatMap(\.users).filter { $0.origin == nil } }

    // MARK: - What the server says of a public chat

    /// It is new, or known already and changed: it stays open, with what is said and written in it.
    func receivePublicChat(_ message: P7Message) async {
        guard let id = message.uint32(forField: "wired.chat.id"), let name = message.string(forField: "wired.chat.name") else { return }
        let chat = chats.first { $0.id == id } ?? Chat(id: id, name: name)
        chat.apply(message)
        appendChat(chat)

        // One whose server is away waits for its return.
        guard chat.isAvailable, !chat.joined, shouldJoinPublicChatAtLogin(id) else { return }
        do {
            try await joinChat(id)
        } catch {
            // Banned, or no longer shared: opening it says so.
            if chat.origin == nil { reportUnlessDisconnected(error) }
        }
    }

    /// Sends something about a chat, and says in words why another server did not take it.
    @discardableResult
    func sendToChat(_ message: P7Message, _ chat: Chat?) async throws -> P7Message? {
        guard let chat, let origin = chat.origin else { return try await send(message) }
        do {
            // Not through `send`, which only keeps the text of an error.
            let response = try await connectionController.socketClient.send(message, on: id)
            if let response, response.name == "wired.error" { throw AsyncConnectionError.serverError(response) }
            return response
        } catch AsyncConnectionError.serverError(let response) {
            let code = response.enumeration(forField: "wired.error").flatMap { spec.errorsByID[Int($0)]?.name }
            if code == "wired.error.not_on_chat" { chat.joined = false }
            let text = chatSentence(for: response, code: code, isJoining: message.name == "wired.chat.join_chat", from: origin)
            throw WiredError(withTitle: origin, message: text)
        }
    }

    func chatSentence(for error: P7Message, code: String?, isJoining: Bool, from origin: String) -> String {
        switch code {
        case "wired.error.permission_denied" where isJoining:
            return String(format: String(localized: "%@ does not let you into this chat."), origin)
        case "wired.error.not_on_chat": return String(localized: "You are no longer in this chat. Join it again.")
        case "wired.error.chat_not_found": return String(format: String(localized: "This was deleted on %@, or is no longer shared."), origin)
        default: return sentence(for: error, from: origin, holdsText: false)
        }
    }

    // MARK: - Sharing one

    func canShareWithLinkedServers(_ chat: Chat) -> Bool {
        !chat.isPrivate && chat.origin == nil && canShareWithLinkedServers(nil) && serverSupports("wired.federation.chat_shares")
    }

    // MARK: - The sections

    /// The chats of each linked server, by its name.
    static func linkedSections(of chats: [Chat]) -> [(origin: String, chats: [Chat])] {
        Dictionary(grouping: chats.filter { $0.origin != nil }) { $0.origin ?? "" }
            .map { ($0.key, $0.value.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    /// Only administrators know the links.
    func linkedServer(named origin: String) -> LinkedServer? { linkedServers?.first { $0.name == origin } }
}

extension Chat {
    /// With its server when it is of another one: « Lounge · The Workshop ».
    var fullName: String { LinkedAuthor.name(name, from: origin) }

    var canWrite: Bool { isAvailable && isWritable }

    func apply(_ message: P7Message) {
        if let name = message.string(forField: "wired.chat.name"), self.name != name { self.name = name }
        origin = message.string(forField: "wired.federation.origin")
        isWritable = message.bool(forField: "wired.chat.writable") ?? true
        sharedWith = (message.stringList(forField: "wired.federation.shared_with") ?? []).filter { !$0.isEmpty }
        let isAvailable = message.bool(forField: "wired.federation.available") ?? true
        if self.isAvailable != isAvailable {
            self.isAvailable = isAvailable
            // Its people go, or come back, all at once: nobody is told of each of them.
            quietUntil = Date().addingTimeInterval(10)
            if !isAvailable { clearAllTyping() }
        }
    }

    /// Whether to tell that somebody came or left.
    func tellsMoves(of user: User) -> Bool { user.origin == nil || quietUntil < Date() }

    /// The people of this server, then those of the others.
    var usersInOrder: [User] { users.contains { $0.origin != nil } ? users.filter { $0.origin == nil } + users.filter { $0.origin != nil } : users }

    /// Above the messages: where they come from, or who else reads them.
    var linkedLine: String? {
        guard let origin else { return ReadElsewhere.line(sharedWith) }
        if !isAvailable { return String(format: String(localized: "%@ is away."), origin) }
        guard canWrite else { return String(format: String(localized: "Shared by %@."), origin) }
        return String(format: String(localized: "Shared by %@. What you write here is read there."), origin)
    }

    /// What stays on this server, among what is about to be sent.
    func staysHere(files: Int, text: String) -> String? {
        guard !sharedWith.isEmpty else { return nil }
        if files > 0 { return String(format: String(localized: "Files are not sent to %@."), ReadElsewhere.names(sharedWith)) }
        guard text.utf8.count > 32 * 1024 else { return nil }
        return String(format: String(localized: "This text is too long to be sent to %@."), ReadElsewhere.names(sharedWith))
    }
}
