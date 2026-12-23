//
//  CorrespondentTests.swift
//  Wired 3Tests
//
//  Who a private conversation is with, once the session has changed.
//

import Foundation
import SwiftData
import Testing
import WiredSwift
@testable import Wired_Client

@MainActor
struct CorrespondentTests {
    private func makeRuntime(users: [User] = [], container: ModelContainer? = nil) -> ConnectionRuntime {
        let controller = ConnectionController(socketClient: SocketClient())
        let runtime = ConnectionRuntime(id: UUID(), connectionController: controller)
        let connection = AsyncConnection(withSpec: spec)
        connection.url = Url(withString: "wired://lea@example.org")
        runtime.connection = connection
        if let container { runtime.attach(modelContext: container.mainContext) }
        open(runtime, userID: 1, users: users)
        return runtime
    }

    /// A session: another number for everyone.
    private func open(_ runtime: ConnectionRuntime, userID: UInt32, users: [User]) {
        runtime.userID = userID
        runtime.status = .connected
        runtime.privileges = [
            "wired.account.message.send_messages": true, "wired.account.message.send_offline_messages": true,
            "wired.account.user.get_info": true
        ]
        let chat = Chat(id: 1, name: "Public")
        chat.users = users
        runtime.chats = [chat]
        runtime.joined = true
    }

    private func user(_ id: UInt32, _ nick: String, login: String = "") -> User {
        let user = User(id: id, nick: nick, icon: Data(), idle: false)
        user.login = login
        return user
    }

    @Test(arguments: ["guest", "Guest", "GUEST", ""])
    func theGuestAccountIdentifiesNobody(login: String) {
        let runtime = makeRuntime(users: [user(7, "Pollux", login: login)])
        #expect(runtime.openPrivateMessageConversation(with: user(7, "Pollux", login: login)).participantLogin == nil)
        #expect(runtime.ensureDirectConversation(nick: "Pollux", userID: 7, login: login).participantLogin == nil)
        #expect(runtime.openOfflineMessageConversation(with: OfflineUser(login: login, nick: "Castor")).participantLogin == nil)
        #expect(MessageConversation(kind: .direct, title: "x", participantLogin: login).participantLogin == nil)

        runtime.receiveOfflineUserList(login: login, nick: "Quelqu'un")
        #expect(runtime.offlineUsers.isEmpty)
    }

    @Test
    func aGuestStillThereAfterAReconnectionIsWrittenToDirectly() {
        let runtime = makeRuntime(users: [user(7, "Pollux")])
        let conversation = runtime.openPrivateMessageConversation(with: user(7, "Pollux", login: "guest"))

        runtime.disconnect()
        #expect(runtime.presence(of: conversation) == .unknown)
        open(runtime, userID: 2, users: [user(31, "Pollux")])

        #expect(runtime.presence(of: conversation) == .connected(userID: 31))
        #expect(runtime.onlineUser(for: conversation)?.id == 31)
        #expect(runtime.resolvedRecipientUserID(for: conversation) == 31)
        #expect(runtime.canSendMessage(to: conversation))
    }

    @Test
    func aGuestWhoLeftCannotBeLeftAMessage() async {
        let runtime = makeRuntime(users: [])
        let conversation = runtime.ensureDirectConversation(nick: "Pollux", userID: nil, login: "guest")

        #expect(runtime.presence(of: conversation) == .absent)
        #expect(!runtime.canSendMessage(to: conversation))
        await #expect(throws: (any Error).self) { try await runtime.sendPrivateMessage("Bonjour", in: conversation) }
        #expect(conversation.messages.isEmpty)
    }

    @Test
    func aStoredLinkToGuestIsForgottenButNotTheMessages() throws {
        let schema = Schema([
            StoredPrivateConversation.self, StoredPrivateMessage.self, StoredBroadcastConversation.self,
            StoredBroadcastMessage.self, StoredMessageSelection.self
        ])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let before = makeRuntime(container: container)
        before.receiveOfflineMessage(fromLogin: "pollux", senderNick: "Pollux", text: "Bonjour", date: .now, isEncrypted: false)
        let stored = try #require(try container.mainContext.fetch(FetchDescriptor<StoredPrivateConversation>()).first)
        stored.participantLogin = "guest"
        try container.mainContext.save()

        let after = makeRuntime(users: [user(9, "Pollux")], container: container)
        let conversation = try #require(after.messageConversations.first)
        #expect(conversation.participantLogin == nil && conversation.messages.count == 1)
        #expect(after.presence(of: conversation) == .connected(userID: 9))

        after.resetUnreads(conversation)
        #expect(try container.mainContext.fetch(FetchDescriptor<StoredPrivateConversation>()).first?.participantLogin == nil)
    }

    @Test
    func anAccountIsFoundAgainOnceTheServerNamedIt() {
        let runtime = makeRuntime(users: [user(7, "Nora", login: "nora")])
        let conversation = runtime.ensureDirectConversation(nick: "Nora", userID: 7, login: "nora")

        runtime.disconnect()
        let nora = user(31, "Nora")
        open(runtime, userID: 2, users: [nora])
        // Someone has that nick: neither here nor gone until the account is known.
        #expect(runtime.presence(of: conversation) == .unknown)
        #expect(runtime.onlineUser(for: conversation) == nil && runtime.resolvedRecipientUserID(for: conversation) == nil)

        nora.login = "Nora"
        #expect(runtime.presence(of: conversation) == .connected(userID: 31))
        #expect(runtime.onlineUser(for: conversation) === nora)
    }

    @Test
    func anAccountReallyGoneIsSaidToBe() {
        let runtime = makeRuntime(users: [user(7, "Nora", login: "nora")])
        let conversation = runtime.ensureDirectConversation(nick: "Nora", userID: 7, login: "nora")
        runtime.disconnect()
        open(runtime, userID: 2, users: [user(3, "Tom", login: "tom")])

        #expect(runtime.presence(of: conversation) == .absent)
        #expect(runtime.canSendMessage(to: conversation), "a message can be left for an account")
    }

    @Test
    func someoneWithTheNickOfAnAccountIsNotWrittenTo() {
        let runtime = makeRuntime(users: [user(7, "Nora", login: "nora")])
        let conversation = runtime.ensureDirectConversation(nick: "Nora", userID: 7, login: "nora")
        runtime.disconnect()
        open(runtime, userID: 2, users: [user(8, "Nora", login: "mallory")])

        #expect(runtime.resolvedRecipientUserID(for: conversation) == nil)
        #expect(runtime.onlineUser(for: conversation) == nil)
        #expect(runtime.presence(of: conversation) == .absent)
    }

    @Test
    func nobodyIsAbsentBeforeTheListOfUsersIsThere() {
        let runtime = makeRuntime(users: [])
        let conversation = runtime.ensureDirectConversation(nick: "Nora", userID: nil, login: "nora")
        runtime.joined = false
        #expect(runtime.presence(of: conversation) == .unknown)
        #expect(runtime.correspondentKey(for: conversation).isEmpty)
    }

    @Test
    func twoPeopleWithTheNickAreNotGuessedBetween() {
        let runtime = makeRuntime(users: [user(7, "Pollux"), user(8, "Pollux")])
        let conversation = runtime.ensureDirectConversation(nick: "Pollux", userID: nil)
        #expect(runtime.presence(of: conversation) == .unknown)
        #expect(runtime.onlineUser(for: conversation) == nil)
    }
}
