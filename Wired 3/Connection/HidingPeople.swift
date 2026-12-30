//
//  HidingPeople.swift
//  Wired 3
//
//  The people the user chose not to see on a server. The rule itself is `HiddenPeople`, in WiredSwift.
//
//  What they write is kept with the rest and only marked (`isHidden`): what is shown, counted or told leaves
//  out what is marked, and everything is back in its place once they are shown again.
//

import Foundation
import WiredSwift

/// Who is hidden on each server, kept on this Mac.
@Observable
@MainActor
final class HiddenPeopleStore {
    static let shared = HiddenPeopleStore()

    private static let prefix = "HiddenPeople|"
    /// Servers where somebody is hidden, by their key.
    private(set) var servers: [String: HiddenPeople] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(Self.prefix) {
            guard let data = value as? Data, let people = try? JSONDecoder().decode(HiddenPeople.self, from: data), !people.people.isEmpty else { continue }
            servers[String(key.dropFirst(Self.prefix.count))] = people
        }
    }

    /// A server is its address: who is hidden there stays hidden whatever account is used, and whether it is
    /// reached by a favourite or not. The port counts, unless it is the usual one.
    static func key(forAddress address: String) -> String? {
        var key = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let usualPort = ":\(Wired.wiredPort)"
        // Two colons and more, without brackets, are an IPv6 address: its end is not a port.
        if key.hasSuffix(usualPort), key.hasPrefix("[") || key.filter({ $0 == ":" }).count == 1 { key.removeLast(usualPort.count) }
        return key.isEmpty ? nil : key
    }

    /// From the key of the messages and of the history, which holds the account too.
    static func key(forConnection connectionKey: String) -> String? {
        key(forAddress: connectionKey.lastIndex(of: "|").map { String(connectionKey[..<$0]) } ?? connectionKey)
    }

    func people(on server: String?) -> HiddenPeople { server.flatMap { servers[$0] } ?? HiddenPeople() }

    func change(on server: String, _ change: (inout HiddenPeople) -> Void) {
        var people = people(on: server)
        change(&people)
        people.forgetEverybodyPresent()
        servers[server] = people.people.isEmpty ? nil : people
        if people.people.isEmpty {
            defaults.removeObject(forKey: Self.prefix + server)
        } else if let data = try? JSONEncoder().encode(people) {
            defaults.set(data, forKey: Self.prefix + server)
        }
    }

    /// Whether a message of the history is from somebody hidden.
    func hides(nick: String, origin: String? = nil, login: String? = nil, onConnection connectionKey: String) -> Bool {
        guard !servers.isEmpty, let server = Self.key(forConnection: connectionKey) else { return false }
        return servers[server]?.hides(nick: nick, origin: origin, login: login) ?? false
    }
}

// MARK: - The rule, for each thing shown

extension ConnectionRuntime {
    /// Most people hide nobody: nothing else is looked at then.
    var hidesSomebody: Bool { !hiddenPeople.people.isEmpty }

    func isHidden(_ user: User) -> Bool {
        guard hidesSomebody, user.id != userID || userID == 0 else { return false }
        if let origin = user.origin {
            return hiddenPeople.hides(nick: user.nick, origin: origin, userID: user.id)
                || user.hiddenNick.map { hiddenPeople.hides(nick: $0, origin: origin) } ?? false
        }
        return hiddenPeople.hides(nick: user.nick, login: user.login, userID: user.id)
            || user.hiddenNick.map { hiddenPeople.hides(nick: $0) } ?? false
    }

    func isHidden(_ user: OfflineUser) -> Bool { hidesSomebody && hiddenPeople.hides(nick: user.nick, login: user.login) }

    /// For the boards, which only tell the nickname: also the one a hidden person has taken since.
    /// `origin` is the linked server they are of: a nickname there is not the same one here.
    func isHidden(nick: String, origin: String? = nil) -> Bool {
        guard hidesSomebody else { return false }
        if hiddenPeople.hides(nick: nick, origin: origin) || (origin == nil && hiddenNewNicks.contains(nick)) { return true }
        // Those who react in a shared chat are only named: « Paul · The Workshop ».
        guard origin == nil, let mark = nick.range(of: " · ", options: .backwards) else { return false }
        return hiddenPeople.hides(nick: String(nick[..<mark.lowerBound]), origin: String(nick[mark.upperBound...]))
    }

    func isHidden(_ conversation: MessageConversation) -> Bool {
        guard hidesSomebody, conversation.kind == .direct, let nick = conversation.participantNick else { return false }
        return hiddenPeople.hides(nick: nick, login: conversation.participantLogin, userID: conversation.participantUserID)
    }

    private func isHidden(_ event: ChatEvent) -> Bool {
        guard hidesSomebody else { return false }
        if let quoted = event.quotedUser { return isHidden(quoted) || isHidden(nick: quoted.nick, origin: quoted.origin) }
        guard event.type != .event else { return false }
        // From the history: its numbers are those of another session.
        if let isOwn = event.isFromCurrentUser { return !isOwn && hiddenPeople.hides(nick: event.user.nick, origin: event.user.origin) }
        return isHidden(event.user)
    }

    /// The name a conversation keeps: that by which its person is hidden, whatever they are called now.
    func conversationNick(of user: User) -> String {
        guard hidesSomebody, isHidden(user), !hiddenPeople.hides(nick: user.nick), let nick = user.hiddenNick else { return user.nick }
        return nick
    }

    func canHide(nick: String, origin: String? = nil) -> Bool {
        var trial = HiddenPeople()
        return trial.hide(nick: nick, origin: origin, ownNick: currentNick)
    }

    // MARK: Marks

    /// Before a message joins its chat.
    func markIfHidden(_ event: ChatEvent) {
        guard isHidden(event) else { return }
        event.isHidden = true
        event.chat.hasHiddenMessages = true
    }

    func markIfHidden(_ conversation: MessageConversation) {
        let isHidden = isHidden(conversation)
        if conversation.isHidden != isHidden { conversation.isHidden = isHidden }
    }

    func markIfHidden(_ thread: BoardThread) {
        let isHidden = !thread.isOwn && isHidden(nick: thread.nick, origin: thread.authorServer)
        if thread.isHidden != isHidden { thread.isHidden = isHidden }
        for post in thread.posts { markIfHidden(post) }
    }

    func markIfHidden(_ post: BoardPost) {
        let isHidden = !post.isOwn && isHidden(nick: post.nick, origin: post.authorServer)
        if post.isHidden != isHidden { post.isHidden = isHidden }
    }

    /// Goes through everything again: somebody was hidden or shown, or is no longer called the same.
    func refreshHidden() {
        let chats = chats + private_chats
        hiddenNewNicks = hidesSomebody ? Set(chats.flatMap(\.users).filter { $0.origin == nil && isHidden($0) }.map(\.nick)) : []

        for chat in chats {
            var hasHidden = false
            for event in chat.messages {
                let isHidden = isHidden(event)
                if event.isHidden != isHidden { event.isHidden = isHidden }
                hasHidden = hasHidden || isHidden
            }
            chat.hasHiddenMessages = hasHidden
            chat.countUnread { isHidden(nick: $0) }
            for user in chat.users where isHidden(user) { chat.clearTyping(userID: user.id) }
        }
        for conversation in messageConversations { markIfHidden(conversation) }
        if messageConversation(withID: selectedMessageConversationID)?.isHidden == true {
            selectedMessageConversationID = messageConversations.first { !$0.isHidden }?.id
        }
        for thread in boardsByPath.values.flatMap(\.threads) { thread.countUnreadReactions { isHidden(nick: $0) } }
        refreshAllBoardUnreadStates()

        if let invitation = heldChatInvitation, !isHidden(invitation) {
            heldChatInvitation = nil
            receive(invitation)
        }
        // What comes back in front of the user is seen at once.
        if selectedTab == .chats, connectionController.isBeingLookedAt(id), let chat = selectedChatID.flatMap({ chat(withID: $0) }) { resetUnreads(chat) }
        connectionController.updateNotificationsBadge()
    }

    // MARK: Who comes, changes and leaves

    var serverKey: String? {
        let address = connectionController.configuration(for: id)?.hostname ?? connection?.url.map { "\($0.hostname):\($0.port)" }
        return address.flatMap { HiddenPeopleStore.key(forAddress: $0) }
    }

    func loadHiddenPeople() {
        hiddenPeople = HiddenPeopleStore.shared.people(on: serverKey)
    }

    func follow(_ user: User) {
        guard hidesSomebody, user.id != userID else { return }
        hiddenPeople.follow(userID: user.id, nick: user.nick, origin: user.origin)
        if user.origin == nil, isHidden(user) { hiddenNewNicks.insert(user.nick) }
    }

    /// To call before the nickname of somebody changes. What they wrote keeps the name they are hidden by, for
    /// when they are gone.
    func rememberHiddenNick(of user: User) {
        if hidesSomebody, hiddenPeople.hides(nick: user.nick, origin: user.origin) { user.hiddenNick = user.nick }
    }

    /// Somebody is no longer in a chat: gone from the server when no other chat holds them.
    func forgetIfGone(userID: UInt32) {
        guard hidesSomebody, !(chats + private_chats).contains(where: { $0.users.contains { $0.id == userID } }) else { return }
        let wasHidden = hiddenPeople.hides(nick: "", userID: userID)
        hiddenPeople.forget(userID: userID)
        if wasHidden { refreshHidden() }
    }

    // MARK: Hide and show

    @discardableResult
    func hide(nick: String, origin: String? = nil, login: String? = nil, userID: UInt32? = nil) -> Bool {
        guard userID == nil || userID != self.userID else { return false }
        // The user may be there twice, under two nicknames: their own account never hides them.
        let login = login?.caseInsensitiveCompare(currentLogin ?? "") == .orderedSame ? nil : login
        guard hiddenPeople.hide(nick: nick, origin: origin, login: login, userID: userID, ownNick: currentNick) else { return false }
        hiddenPeopleChanged()
        guard let serverKey else { return true }
        HiddenPeopleStore.shared.change(on: serverKey) { $0.hide(nick: nick, origin: origin, login: login) }
        for other in connectionController.runtimeStores where other !== self && other.serverKey == serverKey {
            other.hiddenPeople.hide(nick: nick, origin: origin, login: login, userID: userID)
            other.hiddenPeopleChanged()
        }
        return true
    }

    /// `nick` may be one they took since they were hidden.
    func show(nick: String, origin: String? = nil, login: String? = nil, userID: UInt32? = nil) {
        let before = hiddenPeople.people
        hiddenPeople.show(nick: nick, origin: origin, login: login, userID: userID)
        let shown = before.filter { !hiddenPeople.people.contains($0) }
        hiddenPeopleChanged()
        guard let serverKey else { return }
        connectionController.show(shown, on: serverKey, except: self)
    }

    fileprivate func hiddenPeopleChanged() {
        for user in (chats + private_chats).flatMap(\.users) { follow(user) }
        refreshHidden()
        giveBackNicks()
        Task { await lookUpLastReplies() }
    }

    /// Conversations kept the name their person was hidden by.
    private func giveBackNicks() {
        for conversation in messageConversations where conversation.kind == .direct && !conversation.isHidden {
            guard let id = conversation.participantUserID,
                  let nick = peopleHere.first(where: { $0.id == id })?.nick,
                  nick != conversation.participantNick else { continue }
            conversation.participantNick = nick
            conversation.title = nick
        }
    }

    // MARK: Invitations

    private func isHidden(_ invitation: ChatInvitation) -> Bool {
        guard hidesSomebody else { return false }
        return hiddenPeople.hides(nick: invitation.inviterNick ?? "", userID: invitation.inviterUserID)
    }

    /// False when it comes from somebody hidden: it is kept aside.
    @discardableResult
    func receive(_ invitation: ChatInvitation) -> Bool {
        guard !isHidden(invitation) else {
            heldChatInvitation = invitation
            return false
        }
        if chat(withID: invitation.chatID) == nil {
            appendPrivateChat(Chat(id: invitation.chatID, name: "Private Chat", isPrivate: true))
        }
        pendingChatInvitation = invitation
        return true
    }

    // MARK: Boards

    /// Those read last of all in a thread, without what is hidden. The list of threads gives the last reply but not
    /// its author, who is known once the reply came during this session or the thread was opened.
    func lastVisibleReply(of thread: BoardThread) -> String? {
        guard hidesSomebody, var last = thread.lastReplyUUID else { return thread.lastReplyUUID }
        if thread.postsLoaded, thread.posts.contains(where: { $0.uuid == last }) {
            return thread.posts.last { !$0.isHidden && !$0.isThreadBody }?.uuid
        }
        while let origin = thread.replyOrigins[last], isHidden(nick: origin.nick, origin: origin.server) {
            guard let before = origin.before else { return nil }
            last = before
        }
        return last
    }

    /// The linked server of who wrote what a message announces in a thread. In a board of another server,
    /// nobody named means a user of this one.
    func writerServer(of message: P7Message, in thread: BoardThread) -> String? {
        message.string(forField: "wired.federation.author") ?? (message.string(forField: "wired.user.nick") == nil ? thread.authorServer : nil)
    }

    /// What a search found is from somebody hidden, or is in a thread of theirs.
    func isHidden(_ result: BoardSearchResult) -> Bool {
        guard hidesSomebody else { return false }
        return isHidden(nick: result.nick, origin: result.authorServer) || thread(uuid: result.threadUUID)?.isHidden == true
    }

    /// Keeps who sent the reply just announced.
    func noteOrigin(of message: P7Message, in thread: BoardThread, after previous: String?) {
        // Without a post it is an edit, or a server that does not say.
        guard let last = thread.lastReplyUUID, last != previous, message.uuid(forField: "wired.board.post")?.lowercased() == last.lowercased(),
              let nick = message.string(forField: "wired.user.nick") else { return }
        thread.replyOrigins[last] = (nick, writerServer(of: message, in: thread), previous)
    }

    /// An unread thread may only be so because of somebody hidden, who replied while the user was away: its posts
    /// tell. Asked for only when somebody is hidden, and for a few threads.
    func lookUpLastReplies() async {
        guard hidesSomebody, status == .connected, connection != nil else { return }
        let unknown = boardsByPath.values.flatMap(\.threads).filter { thread in
            guard !thread.isHidden, thread.isUnreadThread, let last = thread.lastReplyUUID else { return false }
            return thread.replyOrigins[last] == nil && !thread.posts.contains { $0.uuid == last }
        }
        for thread in unknown.sorted(by: { ($0.lastReplyDate ?? $0.postDate) > ($1.lastReplyDate ?? $1.postDate) }).prefix(30) {
            guard hidesSomebody, status == .connected else { return }
            try? await getPosts(forThread: thread)
        }
    }
}

extension ConnectionController {
    /// Shows people again, from the settings or from another connection to the same server.
    @MainActor
    func show(_ people: [HiddenPeople.Person], on serverKey: String, except runtime: ConnectionRuntime? = nil) {
        HiddenPeopleStore.shared.change(on: serverKey) { hidden in
            for person in people { hidden.show(nick: person.nick, origin: person.origin, login: person.login) }
        }
        for other in runtimeStores where other !== runtime && other.serverKey == serverKey {
            for person in people { other.hiddenPeople.show(nick: person.nick, origin: person.origin, login: person.login) }
            other.hiddenPeopleChanged()
        }
    }
}
